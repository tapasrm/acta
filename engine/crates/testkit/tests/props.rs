use acta_core::pack::{registry_handle, PackHandle, PackId};
use acta_core::runtime::{apply_batch, replay};
use acta_testkit::toy::sample_log;
use proptest::prelude::*;
use serde_json::{json, Value};

fn handle() -> PackHandle {
    acta_testkit::register_all();
    registry_handle(PackId("toy".into())).unwrap()
}

fn cfg() -> Value {
    json!({"periods": 2, "period_seconds": 30})
}

fn any_event() -> impl Strategy<Value = Value> {
    (
        any::<u8>(),
        any::<u8>(),
        any::<u8>(),
        any::<u64>(),
        prop::option::of(any::<u8>()),
    )
        .prop_map(|(tag, id, secs, seq, sup)| {
            let ty = match tag % 4 {
                0 => "tick",
                1 => "tick",
                2 => "goal",
                _ => "void",
            };
            let mut e = json!({
                "id": format!("e{id}"),
                "match_id": "0a1b2c3d-4e5f-6789-abcd-ef0123456789",
                "seq": seq,
                "type": ty,
                "payload": {"seconds": secs % 50},
                "recorded_at": "2026-12-05T10:00:00+05:30",
                "scorer_id": "11111111-1111-1111-1111-111111111111",
                "schema_version": 1
            });
            if let Some(sup) = sup {
                e["supersedes"] = json!(format!("e{sup}"));
            }
            e
        })
}

proptest! {
    #[test]
    fn replay_is_deterministic_and_bounded(seed in any::<u64>()) {
        let h = handle();
        let log = sample_log(seed);
        let a = replay(&h, &cfg(), &log).unwrap();
        let b = replay(&h, &cfg(), &log).unwrap();
        prop_assert_eq!(a.clone(), b);
        prop_assert!(a["period"].as_u64().unwrap() <= 2);
        prop_assert!(a["seconds_in_period"].as_u64().unwrap() <= 30);
        prop_assert_eq!(a["ticks"].as_u64().unwrap(), log.len() as u64);
        if a["match_over"].as_bool().unwrap() {
            prop_assert_eq!(a["seconds_in_period"].as_u64().unwrap(), 30);
        }
    }

    #[test]
    fn replay_never_panics_on_garbage(events in prop::collection::vec(any_event(), 0..30)) {
        let h = handle();
        let res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            replay(&h, &cfg(), &events)
        }));
        prop_assert!(res.is_ok());
    }

    #[test]
    fn apply_batch_never_panics_on_garbage(events in prop::collection::vec(any_event(), 0..30)) {
        let h = handle();
        let res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            apply_batch(&h, &cfg(), &events)
        }));
        prop_assert!(res.is_ok());
    }
}
