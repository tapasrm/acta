use acta_core::pack::{registry_handle, Pack, PackId};
use acta_testkit::toy::ToyPack;

#[test]
fn toy_counts_ticks_and_ends_period() {
    let p = ToyPack;
    let mut s = p
        .init(&serde_json::json!({"periods": 1, "period_seconds": 20}))
        .unwrap();
    for (i, secs) in [10, 5, 5].iter().enumerate() {
        let e = serde_json::json!({"type": "tick", "seq": i as u64 + 1,
            "payload": {"seconds": secs}});
        p.validate(&s, &e).unwrap();
        s = p.apply(&s, &e);
    }
    assert_eq!(p.views(&s)["score"]["seconds_in_period"], 20);
    assert_eq!(p.views(&s)["score"]["period_over"], true);
    assert_eq!(p.views(&s)["score"]["match_over"], true);
}

#[test]
fn toy_rejects_overflowing_tick() {
    let p = ToyPack;
    let s = p
        .init(&serde_json::json!({"periods": 1, "period_seconds": 20}))
        .unwrap();
    let e = serde_json::json!({"type": "tick", "payload": {"seconds": 30}});
    let err = p.validate(&s, &e).unwrap_err();
    assert_eq!(err.code, "E_TICK_RANGE");
}

#[test]
fn toy_rejects_bad_type() {
    let p = ToyPack;
    let s = p
        .init(&serde_json::json!({"periods": 2, "period_seconds": 60}))
        .unwrap();
    let err = p
        .validate(&s, &serde_json::json!({"type": "goal", "payload": {}}))
        .unwrap_err();
    assert_eq!(err.code, "E_BAD_TYPE");
}

#[test]
fn register_all_wires_toy_handle() {
    acta_testkit::register_all();
    let h = registry_handle(PackId("toy".into())).unwrap();
    let s = h
        .init(&serde_json::json!({"periods": 1, "period_seconds": 10}))
        .unwrap();
    assert_eq!(s["period"], 1);
    assert_eq!(s["period_seconds"], 10);
}
