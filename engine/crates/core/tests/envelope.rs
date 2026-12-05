use acta_core::envelope::{Clock, Event};
use std::num::NonZeroU32;

#[test]
fn envelope_round_trips_json() {
    let raw = r#"{
        "id": "f47ac10b-58cc-4372-a567-0e02b2c3d479",
        "match_id": "0a1b2c3d-4e5f-6789-abcd-ef0123456789",
        "seq": 123,
        "type": "delivery",
        "payload": {"runs_off_bat": 4},
        "clock": {"period": 1, "seconds": 2052},
        "recorded_at": "2026-12-05T10:00:00+05:30",
        "received_at": null,
        "scorer_id": "11111111-1111-1111-1111-111111111111",
        "supersedes": null,
        "schema_version": 1
    }"#;
    let e: Event = serde_json::from_str(raw).unwrap();
    assert_eq!(e.seq.get(), 123);
    assert_eq!(e.r#type, "delivery");
    assert_eq!(
        e.clock,
        Some(Clock {
            period: NonZeroU32::new(1).unwrap(),
            seconds: 2052
        })
    );
    let out = serde_json::to_string(&e).unwrap();
    let e2: Event = serde_json::from_str(&out).unwrap();
    assert_eq!(e, e2);
}

#[test]
fn envelope_rejects_non_rfc3339_recorded_at() {
    let raw = r#"{"id":"f47ac10b-58cc-4372-a567-0e02b2c3d479","match_id":"0a1b2c3d-4e5f-6789-abcd-ef0123456789","seq":1,"type":"x","payload":{},"recorded_at":"yesterday","scorer_id":"11111111-1111-1111-1111-111111111111","schema_version":1}"#;
    let err = serde_json::from_str::<Event>(raw).unwrap_err();
    assert!(err.to_string().contains("RFC3339"), "got: {err}");
}

#[test]
fn missing_id_fails_deserialization() {
    let raw = r#"{"match_id":"0a1b2c3d-4e5f-6789-abcd-ef0123456789","seq":1,"type":"x","payload":{},"recorded_at":"2026-01-01T00:00:00Z","scorer_id":"11111111-1111-1111-1111-111111111111","schema_version":1}"#;
    assert!(serde_json::from_str::<Event>(raw).is_err());
}

#[test]
fn optional_fields_default_to_none() {
    let raw = r#"{"id":"f47ac10b-58cc-4372-a567-0e02b2c3d479","match_id":"0a1b2c3d-4e5f-6789-abcd-ef0123456789","seq":1,"type":"match_start","payload":{},"recorded_at":"2026-01-01T00:00:00Z","scorer_id":"11111111-1111-1111-1111-111111111111","schema_version":1}"#;
    let e: Event = serde_json::from_str(raw).unwrap();
    assert_eq!(e.supersedes, None);
    assert_eq!(e.clock, None);
}
const VALID: &str = r#"{"id":"f47ac10b-58cc-4372-a567-0e02b2c3d479","match_id":"0a1b2c3d-4e5f-6789-abcd-ef0123456789","seq":1,"type":"x","payload":{},"clock":{"period":1,"seconds":0},"recorded_at":"2026-01-01T00:00:00.5+05:30","scorer_id":"11111111-1111-1111-1111-111111111111","schema_version":1}"#;

fn with(key: &str, value: serde_json::Value) -> String {
    let mut v: serde_json::Value = serde_json::from_str(VALID).unwrap();
    v[key] = value;
    v.to_string()
}

#[test]
fn valid_envelope_reserializes_byte_for_byte() {
    let e: Event = serde_json::from_str(VALID).unwrap();
    assert_eq!(serde_json::to_string(&e).unwrap(), VALID);
}

#[test]
fn unknown_envelope_fields_are_rejected_not_dropped() {
    let raw = with("extra", serde_json::json!("lost"));
    let err = serde_json::from_str::<Event>(&raw).unwrap_err();
    assert!(err.to_string().contains("extra"), "got: {err}");
    let raw = with(
        "clock",
        serde_json::json!({"period": 1, "seconds": 0, "half": 2}),
    );
    assert!(serde_json::from_str::<Event>(&raw).is_err());
}

#[test]
fn zero_seq_period_and_schema_version_are_rejected() {
    assert!(serde_json::from_str::<Event>(&with("seq", 0.into())).is_err());
    assert!(serde_json::from_str::<Event>(&with("schema_version", 0.into())).is_err());
    let clock = serde_json::json!({"period": 0, "seconds": 0});
    assert!(serde_json::from_str::<Event>(&with("clock", clock)).is_err());
}

#[test]
fn payload_must_be_an_object() {
    assert!(serde_json::from_str::<Event>(&with("payload", serde_json::json!([1, 2]))).is_err());
    assert!(serde_json::from_str::<Event>(&with("payload", serde_json::json!(null))).is_err());
}

#[test]
fn schema_versions_above_one_are_representable() {
    let e: Event = serde_json::from_str(&with("schema_version", 2.into())).unwrap();
    assert_eq!(e.schema_version.get(), 2);
}
