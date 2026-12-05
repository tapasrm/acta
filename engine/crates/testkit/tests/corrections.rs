//! Void/supersede through MatchRuntime and strict replay (ADR-007,
//! amends ADR-108).

use acta_core::error::{codes, EngineError, RuleError};
use acta_core::pack::{Pack, PackHandle};
use acta_core::runtime::{replay, MatchRuntime, Outcome};
use acta_testkit::toy::ToyPack;
use serde_json::{json, Value};
use uuid::Uuid;

const MATCH: &str = "0a1b2c3d-4e5f-6789-abcd-ef0123456789";

fn uuid(n: u128) -> String {
    Uuid::from_u128(n).to_string()
}

fn event(n: u128, ty: &str, payload: Value, supersedes: Option<u128>) -> Value {
    let mut e = json!({
        "id": uuid(n),
        "match_id": MATCH,
        "type": ty,
        "payload": payload,
        "recorded_at": "2026-12-05T10:00:00+05:30",
        "scorer_id": "11111111-1111-1111-1111-111111111111",
        "schema_version": 1
    });
    if let Some(t) = supersedes {
        e["supersedes"] = json!(uuid(t));
    }
    e
}

fn tick(n: u128, secs: u64) -> Value {
    event(n, "tick", json!({"seconds": secs}), None)
}

fn fix(n: u128, secs: u64, target: u128) -> Value {
    event(n, "tick", json!({"seconds": secs}), Some(target))
}

fn void(n: u128, target: u128) -> Value {
    event(n, "void", json!({}), Some(target))
}

fn toy() -> MatchRuntime {
    MatchRuntime::new(
        PackHandle::new(ToyPack),
        Uuid::parse_str(MATCH).unwrap(),
        json!({"periods": 1, "period_seconds": 30}),
    )
    .unwrap()
}

fn code(o: &Outcome) -> &str {
    match o {
        Outcome::Rejected { error } => &error.code,
        other => panic!("expected rejection, got {other:?}"),
    }
}

fn assert_replays(rt: &MatchRuntime) {
    let replayed = replay(
        &PackHandle::new(ToyPack),
        &json!({"periods": 1, "period_seconds": 30}),
        rt.log(),
    )
    .expect("canonical log replays");
    assert_eq!(&replayed, rt.state());
}

#[test]
fn void_removes_its_target() {
    let mut rt = toy();
    let out = rt.apply_batch(&[tick(1, 10), tick(2, 20), void(3, 2)]);
    assert_eq!(out[2], Outcome::Accepted { seq: 3 });
    assert_eq!(rt.state()["seconds_in_period"], 10);
    assert_eq!(rt.state()["ticks"], 1);
    assert_eq!(rt.log().len(), 3); // the void is itself a fact
    assert_replays(&rt);
}

#[test]
fn superseding_event_replaces_its_target() {
    let mut rt = toy();
    let out = rt.apply_batch(&[tick(1, 10), tick(2, 20), fix(3, 5, 2)]);
    assert_eq!(out[2], Outcome::Accepted { seq: 3 });
    assert_eq!(rt.state()["seconds_in_period"], 15);
    assert_eq!(rt.state()["ticks"], 2);
    assert_replays(&rt);
}

#[test]
fn rejected_correction_leaves_its_target_in_place() {
    let mut rt = toy();
    let out = rt.apply_batch(&[tick(1, 10), fix(2, 999, 1)]);
    assert_eq!(code(&out[1]), "E_TICK_RANGE");
    assert_eq!(rt.state()["ticks"], 1);
    assert_eq!(rt.state()["seconds_in_period"], 10);
    // Target is still correctable: the failed attempt didn't consume it.
    assert_eq!(rt.ingest(&void(3, 1)), Outcome::Accepted { seq: 2 });
    assert_replays(&rt);
}

#[test]
fn void_must_name_an_earlier_accepted_event() {
    let mut rt = toy();
    let mut no_target = void(1, 0);
    no_target.as_object_mut().unwrap().remove("supersedes");
    let out = rt.apply_batch(&[no_target, void(2, 77), void(3, 4), tick(4, 5)]);
    assert_eq!(code(&out[0]), codes::E_CORRECTION_TARGET);
    assert_eq!(code(&out[1]), codes::E_CORRECTION_TARGET); // unknown id
    assert_eq!(code(&out[2]), codes::E_CORRECTION_TARGET); // forward ref
    assert_eq!(out[3], Outcome::Accepted { seq: 1 });
    assert_eq!(rt.state()["ticks"], 1);
}

#[test]
fn an_event_cannot_supersede_itself() {
    let mut rt = toy();
    let out = rt.apply_batch(&[fix(1, 5, 1)]);
    assert_eq!(code(&out[0]), codes::E_CORRECTION_TARGET);
}

#[test]
fn voids_cannot_be_voided_or_superseded() {
    let mut rt = toy();
    let out = rt.apply_batch(&[tick(1, 10), void(2, 1), void(3, 2), fix(4, 5, 2)]);
    assert_eq!(code(&out[2]), codes::E_CORRECTION_TARGET);
    assert_eq!(code(&out[3]), codes::E_CORRECTION_TARGET);
}

#[test]
fn a_target_is_corrected_at_most_once() {
    let mut rt = toy();
    let out = rt.apply_batch(&[tick(1, 10), void(2, 1), void(3, 1), fix(4, 5, 1)]);
    assert_eq!(code(&out[2]), codes::E_ALREADY_CORRECTED);
    assert_eq!(code(&out[3]), codes::E_ALREADY_CORRECTED);
    assert_eq!(rt.state()["ticks"], 0);
}

#[test]
fn corrections_can_be_corrected() {
    let mut rt = toy();
    let out = rt.apply_batch(&[tick(1, 10), fix(2, 20, 1), fix(3, 7, 2)]);
    assert!(out.iter().all(|o| matches!(o, Outcome::Accepted { .. })));
    assert_eq!(rt.state()["seconds_in_period"], 7);
    assert_eq!(rt.state()["ticks"], 1);
    assert_replays(&rt);
}

/// `add` requires an earlier `open`, so voiding `open` invalidates later adds.
struct Ledger;
impl Pack for Ledger {
    fn init(&self, _cfg: &Value) -> Result<Value, EngineError> {
        Ok(json!({"open": false, "total": 0}))
    }
    fn validate(&self, s: &Value, e: &Value) -> Result<(), RuleError> {
        match (e["type"].as_str(), s["open"].as_bool()) {
            (Some("open"), _) | (Some("add"), Some(true)) => Ok(()),
            _ => Err(RuleError {
                code: "E_CLOSED".into(),
                message: "ledger not open".into(),
                field: None,
            }),
        }
    }
    fn apply(&self, s: &Value, e: &Value) -> Value {
        match e["type"].as_str() {
            Some("open") => json!({"open": true, "total": s["total"]}),
            _ => json!({"open": true, "total": s["total"].as_u64().unwrap() + 1}),
        }
    }
    fn views(&self, s: &Value) -> Value {
        s.clone()
    }
}

#[test]
fn correction_that_would_invalidate_later_events_is_rejected() {
    let mut rt = MatchRuntime::new(
        PackHandle::new(Ledger),
        Uuid::parse_str(MATCH).unwrap(),
        json!({}),
    )
    .unwrap();
    let out = rt.apply_batch(&[
        event(1, "open", json!({}), None),
        event(2, "add", json!({}), None),
        void(3, 1),
    ]);
    assert_eq!(code(&out[2]), codes::E_CORRECTION_CONFLICT);
    let Outcome::Rejected { error } = &out[2] else {
        unreachable!()
    };
    assert!(error.message.contains(&uuid(2)), "{}", error.message);
    assert_eq!(rt.state()["total"], 1);
    assert_eq!(rt.log().len(), 2);
}

fn canonical_log(events: &[Value]) -> Vec<Value> {
    events
        .iter()
        .enumerate()
        .map(|(i, e)| {
            let mut e = e.clone();
            e["seq"] = json!(i + 1);
            e
        })
        .collect()
}

fn replay_err(log: &[Value]) -> String {
    let cfg = json!({"periods": 1, "period_seconds": 30});
    match replay(&PackHandle::new(ToyPack), &cfg, log) {
        Err(EngineError::Rule(e)) => e.code,
        other => panic!("expected rule error, got {other:?}"),
    }
}

#[test]
fn replay_requires_contiguous_seq_from_one() {
    let mut log = canonical_log(&[tick(1, 5), tick(2, 5)]);
    log[1]["seq"] = json!(3);
    assert_eq!(replay_err(&log), codes::E_SEQ);
    let mut log = canonical_log(&[tick(1, 5)]);
    log[0].as_object_mut().unwrap().remove("seq");
    assert_eq!(replay_err(&log), codes::E_SEQ);
}

#[test]
fn replay_rejects_forward_corrections() {
    let log = canonical_log(&[void(1, 2), tick(2, 5)]);
    assert_eq!(replay_err(&log), codes::E_CORRECTION_TARGET);
}

#[test]
fn replay_rejects_duplicate_ids_and_mixed_matches() {
    assert_eq!(
        replay_err(&canonical_log(&[tick(1, 5), tick(1, 5)])),
        codes::E_DUPLICATE_ID
    );
    let mut other = tick(2, 5);
    other["match_id"] = json!(uuid(9));
    assert_eq!(
        replay_err(&canonical_log(&[tick(1, 5), other])),
        codes::E_MATCH_MISMATCH
    );
}

#[test]
fn from_log_resumes_ingest_where_the_log_ends() {
    let mut rt = toy();
    rt.apply_batch(&[tick(1, 10), tick(2, 5), void(3, 2)]);
    let mut resumed = MatchRuntime::from_log(
        PackHandle::new(ToyPack),
        Uuid::parse_str(MATCH).unwrap(),
        json!({"periods": 1, "period_seconds": 30}),
        rt.log(),
    )
    .unwrap();
    assert_eq!(resumed.state(), rt.state());
    assert_eq!(resumed.ingest(&tick(1, 10)), Outcome::Duplicate { seq: 1 });
    assert_eq!(
        code(&resumed.ingest(&void(4, 2))),
        codes::E_ALREADY_CORRECTED
    );
    assert_eq!(resumed.ingest(&tick(5, 1)), Outcome::Accepted { seq: 4 });
}
