//! MatchRuntime ingest (spec §6.1, §8; ADR-007).

use acta_core::error::codes;
use acta_core::pack::PackHandle;
use acta_core::runtime::{MatchRuntime, Outcome};
use acta_testkit::toy::ToyPack;
use serde_json::{json, Value};
use uuid::Uuid;

const MATCH: &str = "0a1b2c3d-4e5f-6789-abcd-ef0123456789";

fn uuid(n: u128) -> String {
    Uuid::from_u128(n).to_string()
}

/// Client-side event: no `seq` (the runtime assigns it).
fn tick(n: u128, secs: u64) -> Value {
    json!({
        "id": uuid(n),
        "match_id": MATCH,
        "type": "tick",
        "payload": {"seconds": secs},
        "recorded_at": "2026-12-05T10:00:00+05:30",
        "scorer_id": "11111111-1111-1111-1111-111111111111",
        "schema_version": 1
    })
}

fn runtime() -> MatchRuntime {
    MatchRuntime::new(
        PackHandle::new(ToyPack),
        Uuid::parse_str(MATCH).unwrap(),
        json!({"periods": 1, "period_seconds": 30}),
    )
    .unwrap()
}

fn rejected_code(o: &Outcome) -> &str {
    match o {
        Outcome::Rejected { error } => &error.code,
        other => panic!("expected rejection, got {other:?}"),
    }
}

#[test]
fn accepted_events_get_contiguous_server_seq() {
    let mut rt = runtime();
    let out = rt.apply_batch(&[tick(1, 5), tick(2, 5)]);
    assert_eq!(
        out,
        vec![Outcome::Accepted { seq: 1 }, Outcome::Accepted { seq: 2 }]
    );
    assert_eq!(rt.log()[0]["seq"], 1);
    assert_eq!(rt.log()[1]["seq"], 2);
    assert_eq!(rt.state()["seconds_in_period"], 10);
}

#[test]
fn client_supplied_seq_is_overwritten() {
    let mut rt = runtime();
    let mut e = tick(1, 5);
    e["seq"] = json!(99);
    assert_eq!(rt.apply_batch(&[e]), vec![Outcome::Accepted { seq: 1 }]);
    assert_eq!(rt.log()[0]["seq"], 1);
}

#[test]
fn rejected_events_do_not_consume_seq_or_mutate_state() {
    let mut rt = runtime();
    let out = rt.apply_batch(&[tick(1, 5), tick(2, 999), tick(3, 5)]);
    assert_eq!(out[0], Outcome::Accepted { seq: 1 });
    assert_eq!(rejected_code(&out[1]), "E_TICK_RANGE");
    assert_eq!(out[2], Outcome::Accepted { seq: 2 });
    assert_eq!(rt.log().len(), 2);
    assert_eq!(rt.state()["ticks"], 2);
}

#[test]
fn malformed_envelopes_are_rejected() {
    let mut rt = runtime();
    let mut not_uuid = tick(1, 5);
    not_uuid["id"] = json!("toy-1");
    let mut bad_time = tick(2, 5);
    bad_time["recorded_at"] = json!("yesterday");
    let mut extra = tick(3, 5);
    extra["extra"] = json!(true);
    let mut empty_type = tick(4, 5);
    empty_type["type"] = json!("");
    let out = rt.apply_batch(&[not_uuid, bad_time, extra, empty_type, json!([1])]);
    for o in &out {
        assert_eq!(rejected_code(o), codes::E_BAD_ENVELOPE);
    }
    assert!(rt.log().is_empty());
}

#[test]
fn events_for_another_match_are_rejected() {
    let mut rt = runtime();
    let mut e = tick(1, 5);
    e["match_id"] = json!(uuid(42));
    let out = rt.apply_batch(&[e]);
    assert_eq!(rejected_code(&out[0]), codes::E_MATCH_MISMATCH);
}

#[test]
fn stored_events_are_canonical_envelopes() {
    let mut rt = runtime();
    let mut e = tick(1, 5);
    e["supersedes"] = Value::Null;
    e["clock"] = Value::Null;
    e["id"] = json!(uuid(1).to_uppercase());
    rt.apply_batch(&[e]);
    let stored = &rt.log()[0];
    assert!(stored.get("supersedes").is_none());
    assert!(stored.get("clock").is_none());
    assert_eq!(stored["id"], uuid(1));
}

#[test]
fn outcomes_serialize_with_a_status_tag() {
    let mut rt = runtime();
    let out = rt.apply_batch(&[tick(1, 5), tick(2, 999)]);
    assert_eq!(
        serde_json::to_value(&out[0]).unwrap(),
        json!({"status": "accepted", "seq": 1})
    );
    let rejected = serde_json::to_value(&out[1]).unwrap();
    assert_eq!(rejected["status"], "rejected");
    assert_eq!(rejected["error"]["code"], "E_TICK_RANGE");
}
#[test]
fn resending_an_accepted_id_is_a_no_op_duplicate() {
    let mut rt = runtime();
    rt.apply_batch(&[tick(1, 5), tick(2, 5)]);
    let before = rt.state().clone();
    let out = rt.apply_batch(&[tick(1, 5)]);
    assert_eq!(out, vec![Outcome::Duplicate { seq: 1 }]);
    assert_eq!(rt.state(), &before);
    assert_eq!(rt.log().len(), 2);
}

#[test]
fn duplicate_within_one_batch_reports_the_first_seq() {
    let mut rt = runtime();
    let out = rt.apply_batch(&[tick(1, 5), tick(1, 5)]);
    assert_eq!(
        out,
        vec![Outcome::Accepted { seq: 1 }, Outcome::Duplicate { seq: 1 }]
    );
}

#[test]
fn retry_with_new_received_at_or_seq_hint_is_still_a_duplicate() {
    let mut rt = runtime();
    let mut first = tick(1, 5);
    first["received_at"] = json!("2026-12-05T10:00:01+05:30");
    rt.apply_batch(&[first]);
    let mut retry = tick(1, 5);
    retry["received_at"] = json!("2026-12-05T10:05:00+05:30");
    retry["seq"] = json!(7);
    assert_eq!(
        rt.apply_batch(&[retry]),
        vec![Outcome::Duplicate { seq: 1 }]
    );
}

#[test]
fn reused_id_with_different_content_is_a_conflict() {
    let mut rt = runtime();
    rt.apply_batch(&[tick(1, 5)]);
    let out = rt.apply_batch(&[tick(1, 6)]);
    assert_eq!(rejected_code(&out[0]), codes::E_ID_CONFLICT);
    assert_eq!(rt.state()["seconds_in_period"], 5);
}

#[test]
fn a_rejected_id_may_be_retried() {
    let mut rt = runtime();
    let out = rt.apply_batch(&[tick(1, 999), tick(1, 5)]);
    assert_eq!(rejected_code(&out[0]), "E_TICK_RANGE");
    assert_eq!(out[1], Outcome::Accepted { seq: 1 });
}
