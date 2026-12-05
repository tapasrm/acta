use acta_core::canonical::to_canonical_string;
use acta_core::pack::{registry_handle, PackHandle, PackId};
use acta_core::runtime::{replay, MatchRuntime, Outcome};
use acta_testkit::toy::sample_log;
use proptest::prelude::*;
use serde_json::{json, Value};
use uuid::Uuid;

const MATCH: &str = "0a1b2c3d-4e5f-6789-abcd-ef0123456789";

fn handle() -> PackHandle {
    acta_testkit::register_all();
    registry_handle(PackId("toy".into())).unwrap()
}

fn cfg() -> Value {
    json!({"periods": 2, "period_seconds": 30})
}

/// Ids from a small space so duplicates, conflicts and correction targets
/// (valid, forward, dangling, voids, already-corrected) all occur.
fn small_id(n: u8) -> String {
    Uuid::from_u128(u128::from(n % 24) + 1).to_string()
}

fn any_event() -> impl Strategy<Value = Value> {
    (
        any::<u8>(),
        any::<u8>(),
        any::<u8>(),
        any::<u64>(),
        prop::option::of(any::<u8>()),
        any::<u8>(),
    )
        .prop_map(|(tag, id, secs, seq, sup, garble)| {
            let ty = match tag % 4 {
                0 | 1 => "tick",
                2 => "goal",
                _ => "void",
            };
            let mut e = json!({
                "id": small_id(id),
                "match_id": MATCH,
                "seq": seq,
                "type": ty,
                "payload": {"seconds": secs % 50},
                "recorded_at": "2026-12-05T10:00:00+05:30",
                "scorer_id": "11111111-1111-1111-1111-111111111111",
                "schema_version": 1
            });
            if let Some(sup) = sup {
                e["supersedes"] = json!(small_id(sup));
            }
            match garble % 16 {
                0 => e["match_id"] = json!(small_id(0)),
                1 => e["recorded_at"] = json!("soon"),
                2 => e["extra"] = json!(1),
                3 => e["id"] = json!(format!("e{id}")),
                _ => {}
            }
            e
        })
}

proptest! {
    #[test]
    fn replay_is_deterministic_and_bounded(seed in any::<u64>()) {
        let h = handle();
        let log = sample_log(seed);
        let mut rt = MatchRuntime::new(h.clone(), Uuid::parse_str(MATCH).unwrap(), cfg()).unwrap();
        let all_accepted = rt
            .apply_batch(&log)
            .iter()
            .all(|o| matches!(o, Outcome::Accepted { .. }));
        prop_assert!(all_accepted);
        let a = replay(&h, &cfg(), rt.log()).unwrap();
        let b = replay(&h, &cfg(), rt.log()).unwrap();
        prop_assert_eq!(to_canonical_string(&a), to_canonical_string(&b));
        prop_assert!(a["period"].as_u64().unwrap() <= 2);
        prop_assert!(a["seconds_in_period"].as_u64().unwrap() <= 30);
        prop_assert_eq!(a["ticks"].as_u64().unwrap(), log.len() as u64);
        if a["match_over"].as_bool().unwrap() {
            prop_assert_eq!(a["seconds_in_period"].as_u64().unwrap(), 30);
        }
    }

    /// Whatever ingest accepts, replay of the resulting log reproduces the
    /// ingested state byte-for-byte; seq stays contiguous; no panics.
    #[test]
    fn ingest_then_replay_agrees_on_garbage(events in prop::collection::vec(any_event(), 0..40)) {
        let h = handle();
        let mut rt = MatchRuntime::new(h.clone(), Uuid::parse_str(MATCH).unwrap(), cfg()).unwrap();
        let outcomes = rt.apply_batch(&events);
        prop_assert_eq!(outcomes.len(), events.len());
        let is_accepted = |o: &&Outcome| matches!(o, Outcome::Accepted { .. });
        let accepted = outcomes.iter().filter(is_accepted).count();
        prop_assert_eq!(accepted, rt.log().len());
        for (i, e) in rt.log().iter().enumerate() {
            prop_assert_eq!(e["seq"].as_u64(), Some(i as u64 + 1));
        }
        let replayed = replay(&h, &cfg(), rt.log());
        prop_assert!(replayed.is_ok(), "accepted log failed replay: {:?}", replayed);
        prop_assert_eq!(to_canonical_string(&replayed.unwrap()), to_canonical_string(rt.state()));
    }

    #[test]
    fn replay_never_panics_on_garbage(events in prop::collection::vec(any_event(), 0..30)) {
        let h = handle();
        let res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            replay(&h, &cfg(), &events)
        }));
        prop_assert!(res.is_ok());
    }
}
