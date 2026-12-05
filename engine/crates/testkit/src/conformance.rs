//! Conformance suite v1 — every sport pack must pass (spec §4.5).
//!
//! Given a pack, a config and valid sample logs (client-side events; any
//! `seq` is ignored), the suite checks:
//!
//! - **ingest** — every sample event is accepted in order with
//!   `seq == position + 1`;
//! - **numeric policy** — no float anywhere in state or views after any
//!   event (ADR-005);
//! - **determinism** — replaying the canonical log twice gives
//!   byte-identical canonical JSON, equal to the ingested state (spec §10);
//! - **prefix** — replay of every prefix equals the state ingest held after
//!   that many events;
//! - **idempotency** — re-sending an accepted event is `Duplicate` with no
//!   state change; a reused id with new content is `E_ID_CONFLICT`; a log
//!   containing a repeated id fails replay with `E_DUPLICATE_ID`;
//! - **void equivalence** — voiding event `t` gives the state of folding
//!   the log without `t` (or both are invalid);
//! - **supersede equivalence** — superseding `t` with a copy gives the
//!   state of folding the log without `t`, then the copy (or both are
//!   invalid).
//!
//! Correction expectations come from a pack-level reference fold that
//! keeps every event's original `seq`, independent of the runtime, so
//! packs may legitimately record `seq` in state.

use acta_core::canonical::{find_float, to_canonical_string};
use acta_core::error::{codes, EngineError};
use acta_core::pack::PackHandle;
use acta_core::runtime::{replay, MatchRuntime, Outcome, VOID};
use serde_json::{json, Value};
use std::collections::HashSet;
use uuid::Uuid;

pub struct Report {
    failures: Vec<String>,
}

impl Report {
    pub fn is_ok(&self) -> bool {
        self.failures.is_empty()
    }

    pub fn failures(&self) -> &[String] {
        &self.failures
    }

    fn fail(&mut self, msg: impl Into<String>) {
        self.failures.push(msg.into());
    }
}

/// Run the suite against one sample log.
pub fn run_suite(h: &PackHandle, cfg: &Value, log: &[Value]) -> Report {
    let mut report = Report {
        failures: Vec::new(),
    };
    check_log(h, cfg, log, &mut report);
    report
}

/// Run the suite over `make_log(seed)` for each seed in `seeds`.
pub fn run_suite_seeds<F>(
    h: &PackHandle,
    cfg: &Value,
    seeds: std::ops::Range<u64>,
    make_log: F,
) -> Report
where
    F: Fn(u64) -> Vec<Value>,
{
    let mut report = Report {
        failures: Vec::new(),
    };
    for seed in seeds {
        check_log(h, cfg, &make_log(seed), &mut report);
    }
    report
}

fn replay_bytes(h: &PackHandle, cfg: &Value, log: &[Value]) -> Result<String, String> {
    replay(h, cfg, log)
        .map(|s| to_canonical_string(&s))
        .map_err(|e| e.to_string())
}

/// Reference semantics for corrections: plain `validate`/`apply` over
/// `events`, skipping voids and any event another event supersedes.
fn reference_fold(h: &PackHandle, cfg: &Value, events: &[Value]) -> Result<String, String> {
    let excluded: HashSet<&str> = events
        .iter()
        .filter_map(|e| e["supersedes"].as_str())
        .collect();
    let mut state = h.init(cfg).map_err(|e| e.to_string())?;
    for e in events {
        if e["type"] == VOID || e["id"].as_str().is_some_and(|id| excluded.contains(id)) {
            continue;
        }
        h.validate(&state, e).map_err(|err| err.to_string())?;
        state = h.apply(&state, e);
    }
    Ok(to_canonical_string(&state))
}

/// Reassign `seq` 1..=n so an edited log is a valid canonical log.
fn renumber(events: impl IntoIterator<Item = Value>) -> Vec<Value> {
    events
        .into_iter()
        .enumerate()
        .map(|(i, mut e)| {
            e["seq"] = json!(i + 1);
            e
        })
        .collect()
}

/// A conformance-generated id, distinct from any sample-log id in practice.
fn suite_id(n: u64) -> String {
    Uuid::from_u128((0x00C0_F04A_2CE5_u128 << 64) | u128::from(n)).to_string()
}

/// Correction event derived from `target`: same envelope, new id.
fn correction(target: &Value, id: String, ty: Option<&str>) -> Value {
    let mut e = target.clone();
    let obj = e.as_object_mut().expect("canonical event is an object");
    obj.remove("seq");
    obj.remove("received_at");
    obj.insert("id".into(), json!(id));
    obj.insert("supersedes".into(), target["id"].clone());
    if let Some(ty) = ty {
        obj.insert("type".into(), json!(ty));
        obj.insert("payload".into(), json!({}));
        obj.remove("clock");
    }
    e
}

fn check_float(report: &mut Report, what: &str, v: &Value) {
    if let Some(path) = find_float(v) {
        report.fail(format!("numeric policy: float in {what} at {path:?}"));
    }
}

fn check_log(h: &PackHandle, cfg: &Value, log: &[Value], report: &mut Report) {
    // Ingest: every sample event is accepted in order.
    let Some(match_id) = log
        .first()
        .and_then(|e| e["match_id"].as_str())
        .and_then(|s| Uuid::parse_str(s).ok())
        .or(log.is_empty().then(Uuid::nil))
    else {
        return report.fail("ingest: first event has no UUID match_id");
    };
    let mut rt = match MatchRuntime::new(h.clone(), match_id, cfg.clone()) {
        Ok(rt) => rt,
        Err(e) => return report.fail(format!("init failed: {e}")),
    };
    let mut prefix_states = vec![to_canonical_string(rt.state())];
    check_float(report, "initial state", rt.state());
    for (i, e) in log.iter().enumerate() {
        match rt.ingest(e) {
            Outcome::Accepted { seq } if seq == i as u64 + 1 => {}
            other => {
                return report.fail(format!("ingest: sample event {i} not accepted: {other:?}"));
            }
        }
        check_float(report, &format!("state after event {i}"), rt.state());
        check_float(report, &format!("views after event {i}"), &rt.views());
        prefix_states.push(to_canonical_string(rt.state()));
    }
    let canonical = rt.log().to_vec();
    let final_state = to_canonical_string(rt.state());

    // Determinism: byte-identical replays, equal to the ingested state.
    match (
        replay_bytes(h, cfg, &canonical),
        replay_bytes(h, cfg, &canonical),
    ) {
        (Ok(a), Ok(b)) if a == b && a == final_state => {}
        (Ok(a), Ok(b)) if a == b => report.fail("determinism: replay differs from ingested state"),
        (Ok(_), Ok(_)) => report.fail("determinism: replay of the same log differed"),
        (Err(e), _) | (_, Err(e)) => report.fail(format!("replay failed on canonical log: {e}")),
    }

    // Prefix: replay(log[..k]) == state ingest held after k events.
    for (k, expected) in prefix_states.iter().enumerate() {
        if replay_bytes(h, cfg, &canonical[..k]).as_ref() != Ok(expected) {
            report.fail(format!("prefix: replay of first {k} events diverged"));
            break;
        }
    }

    let Some(first) = canonical.first() else {
        return;
    };

    // Idempotency.
    let mut dup_rt = rt.clone();
    for (seq, e) in [
        (1, first),
        (canonical.len() as u64, &canonical[canonical.len() - 1]),
    ] {
        if dup_rt.ingest(e) != (Outcome::Duplicate { seq }) {
            report.fail(format!("idempotency: re-sent seq {seq} not a duplicate"));
        }
    }
    if to_canonical_string(dup_rt.state()) != final_state {
        report.fail("idempotency: duplicate changed state");
    }
    let mut changed = first.clone();
    changed["payload"]["__conformance"] = json!(1);
    match dup_rt.ingest(&changed) {
        Outcome::Rejected { error } if error.code == codes::E_ID_CONFLICT => {}
        other => report.fail(format!("idempotency: reused id accepted: {other:?}")),
    }
    let mut with_dup = canonical.clone();
    with_dup.push(first.clone());
    match replay(h, cfg, &renumber(with_dup)) {
        Err(EngineError::Rule(e)) if e.code == codes::E_DUPLICATE_ID => {}
        other => report.fail(format!("idempotency: replay with repeated id: {other:?}")),
    }

    // Correction equivalence, for a spread of plain (uncorrected,
    // unreferenced, non-void) targets.
    let referenced: HashSet<&str> = canonical
        .iter()
        .filter_map(|e| e["supersedes"].as_str())
        .collect();
    let n = canonical.len();
    let mut targets: Vec<usize> = vec![0, n / 2, n - 1];
    targets.dedup();
    for (k, &t) in targets.iter().enumerate() {
        let target = &canonical[t];
        let tid = target["id"].as_str().unwrap_or_default();
        if target["type"] == VOID || target.get("supersedes").is_some() || referenced.contains(tid)
        {
            continue;
        }
        let mut without: Vec<Value> = canonical.clone();
        without.remove(t);

        let void = correction(target, suite_id(2 * k as u64), Some(VOID));
        let expected = reference_fold(h, cfg, &without);
        check_correction(h, cfg, report, "void", &rt, &void, expected);

        // The pack sees the superseding event in canonical form at seq n+1.
        let fix = correction(target, suite_id(2 * k as u64 + 1), None);
        let mut applied = fix.clone();
        applied["seq"] = json!(n + 1);
        if let Some(obj) = applied.as_object_mut() {
            obj.remove("supersedes");
        }
        without.push(applied);
        let expected = reference_fold(h, cfg, &without);
        check_correction(h, cfg, report, "supersede", &rt, &fix, expected);
    }
}

fn check_correction(
    h: &PackHandle,
    cfg: &Value,
    report: &mut Report,
    kind: &str,
    rt: &MatchRuntime,
    correction: &Value,
    expected: Result<String, String>,
) {
    let mut rt = rt.clone();
    let outcome = rt.ingest(correction);
    match (&outcome, &expected) {
        (Outcome::Accepted { .. }, Ok(want)) => {
            let got = to_canonical_string(rt.state());
            if &got != want {
                report.fail(format!("{kind} equivalence: corrected state diverged"));
            }
            if replay_bytes(h, cfg, rt.log()) != Ok(got) {
                report.fail(format!(
                    "{kind}: replay of corrected log diverged from ingest"
                ));
            }
        }
        (Outcome::Rejected { .. }, Err(_)) => {}
        _ => report.fail(format!(
            "{kind} equivalence: ingest {outcome:?} but edited log {}",
            if expected.is_ok() { "replays" } else { "fails" }
        )),
    }
}
