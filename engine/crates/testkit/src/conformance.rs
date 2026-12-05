//! Conformance suite v0 — every sport pack must pass (spec §4.5).
//!
//! Properties: determinism (replay twice → byte-identical state),
//! prefix property (replay of any prefix equals its `apply_batch`),
//! void/supersede filtered-replay equivalence, prefix-continuation
//! integrity, and duplicate-id detection. A pack is tested against
//! seeded sample logs supplied by the pack author (`make_log`).

use acta_core::pack::PackHandle;
use acta_core::runtime::{apply_batch, replay};
use serde_json::{json, Value};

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
}

fn replay_value(h: &PackHandle, cfg: &Value, events: &[Value]) -> Result<Value, String> {
    replay(h, cfg, events).map_err(|e| e.to_string())
}

fn void_event(target_id: &str, seq: u64) -> Value {
    json!({
        "id": format!("conformance-void-{seq}"),
        "match_id": "0a1b2c3d-4e5f-6789-abcd-ef0123456789",
        "seq": seq,
        "type": "void",
        "payload": {},
        "recorded_at": "2026-12-05T10:00:00+05:30",
        "scorer_id": "11111111-1111-1111-1111-111111111111",
        "supersedes": target_id,
        "schema_version": 1
    })
}

fn apply_rest(h: &PackHandle, mut state: Value, events: &[Value]) -> Result<Value, String> {
    for e in events {
        h.validate(&state, e).map_err(|err| err.to_string())?;
        state = h.apply(&state, e);
    }
    Ok(state)
}

fn check_log(h: &PackHandle, cfg: &Value, log: &[Value], report: &mut Report) {
    // Determinism: same log twice → byte-identical state.
    let first = replay_value(h, cfg, log);
    let second = replay_value(h, cfg, log);
    match (&first, &second) {
        (Ok(a), Ok(b)) if a == b => {}
        (Ok(_), Ok(_)) => report
            .failures
            .push("determinism: replay of the same log differed".into()),
        (Err(e), _) | (_, Err(e)) => report
            .failures
            .push(format!("replay failed on valid log: {e}")),
    }

    // Prefix property: replay(prefix) == apply_batch(prefix) for all k.
    for k in 0..=log.len() {
        let replayed = replay_value(h, cfg, &log[..k]);
        let batched = apply_batch(h, cfg, &log[..k])
            .map(|(state, _)| state)
            .map_err(|e| e.to_string());
        if replayed != batched {
            report
                .failures
                .push(format!("prefix property: mismatch at k={k}"));
            break;
        }
    }

    // Void equivalence: log + void(target) replays like log without target.
    if !log.is_empty() {
        let i = log.len() / 2;
        let target = log[i]["id"].as_str().unwrap_or_default().to_string();
        let mut with_void = log.to_vec();
        with_void.push(void_event(&target, u64::MAX));
        let mut without = log.to_vec();
        without.remove(i);
        if replay_value(h, cfg, &with_void) != replay_value(h, cfg, &without) {
            report
                .failures
                .push("void equivalence: voided log diverged".into());
        }
    }

    // Integrity: replay(prefix) then apply the rest == replay(all).
    if log.len() >= 2 {
        let k = log.len() / 2;
        let prefix = replay_value(h, cfg, &log[..k]);
        match (prefix, replay_value(h, cfg, log)) {
            (Ok(prefix_state), Ok(all)) => {
                if apply_rest(h, prefix_state, &log[k..]) != Ok(all) {
                    report
                        .failures
                        .push("integrity: continuation diverged".into());
                }
            }
            _ => report
                .failures
                .push("integrity: replay failed during check".into()),
        }
    }

    // Duplicate ids must be rejected.
    if let Some(first) = log.first() {
        let mut dup = log.to_vec();
        dup.push(first.clone());
        match replay_value(h, cfg, &dup) {
            Err(msg) if msg.contains("E_DUPLICATE_ID") => {}
            Err(msg) => report
                .failures
                .push(format!("duplicate: wrong error {msg}")),
            Ok(_) => report
                .failures
                .push("duplicate: duplicate id accepted".into()),
        }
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
