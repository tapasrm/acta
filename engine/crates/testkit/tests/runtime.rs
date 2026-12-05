use acta_core::pack::{registry_handle, PackHandle, PackId};
use acta_core::runtime::{apply_batch, replay};
use serde_json::{json, Value};

fn tick(seq: u64, secs: u64) -> Value {
    json!({
        "id": format!("00000000-0000-0000-0000-{seq:012}"),
        "match_id": "0a1b2c3d-4e5f-6789-abcd-ef0123456789",
        "seq": seq,
        "type": "tick",
        "payload": {"seconds": secs},
        "recorded_at": "2026-12-05T10:00:00+05:30",
        "scorer_id": "11111111-1111-1111-1111-111111111111",
        "schema_version": 1
    })
}

fn bad_tick(seq: u64) -> Value {
    let mut e = tick(seq, 0);
    e["payload"] = json!({"seconds": 999}); // out of range
    e
}

fn handle() -> PackHandle {
    acta_testkit::register_all();
    registry_handle(PackId("toy".into())).unwrap()
}

fn cfg() -> Value {
    json!({"periods": 1, "period_seconds": 30})
}

#[test]
fn replay_folds_events_in_order() {
    let h = handle();
    let events = vec![tick(1, 10), tick(2, 20)];
    let s = replay(&h, &cfg(), &events).unwrap();
    assert_eq!(s["seconds_in_period"], 30);
    assert_eq!(s["period_over"], true);
}

#[test]
fn apply_batch_reports_rejections_without_mutating_state() {
    let h = handle();
    let events = vec![tick(1, 10), bad_tick(2), tick(3, 10)];
    let (state, results) = apply_batch(&h, &cfg(), &events).unwrap();
    assert_eq!(results.len(), 3);
    assert!(results[0].is_ok());
    assert!(results[1].is_err());
    assert!(results[2].is_ok());
    assert_eq!(state["ticks"], 2);
    assert_eq!(state["seconds_in_period"], 20);
}

#[test]
fn duplicate_id_is_detected() {
    let h = handle();
    let first = tick(1, 10);
    let dup = {
        let mut d = first.clone();
        d["seq"] = json!(2);
        d
    };
    let (state, results) = apply_batch(&h, &cfg(), &[first, dup]).unwrap();
    assert!(matches!(&results[1], Err(e) if e.code == "E_DUPLICATE_ID"));
    assert_eq!(state["ticks"], 1); // duplicate never applied
}
fn tick_with_id(seq: u64, secs: u64, id: &str) -> Value {
    let mut e = tick(seq, secs);
    e["id"] = json!(id);
    e
}

fn void_event(seq: u64, target: &str) -> Value {
    json!({
        "id": format!("void-{seq}"),
        "match_id": "0a1b2c3d-4e5f-6789-abcd-ef0123456789",
        "seq": seq,
        "type": "void",
        "payload": {},
        "recorded_at": "2026-12-05T10:00:00+05:30",
        "scorer_id": "11111111-1111-1111-1111-111111111111",
        "supersedes": target,
        "schema_version": 1
    })
}

#[test]
fn voided_event_excluded_from_replay() {
    let h = handle();
    let events = vec![
        tick_with_id(1, 10, "A"),
        tick_with_id(2, 20, "B"),
        void_event(3, "B"),
    ];
    let s = replay(&h, &cfg(), &events).unwrap();
    assert_eq!(s["seconds_in_period"], 10); // only event A applied
    assert_eq!(s["ticks"], 1);
}

#[test]
fn superseding_event_replaces_target() {
    let h = handle();
    let mut corrected = tick_with_id(3, 5, "C");
    corrected["supersedes"] = json!("B");
    let events = vec![
        tick_with_id(1, 10, "A"),
        tick_with_id(2, 20, "B"),
        corrected,
    ];
    let s = replay(&h, &cfg(), &events).unwrap();
    assert_eq!(s["seconds_in_period"], 15); // A + C, B superseded
    assert_eq!(s["ticks"], 2);
}
