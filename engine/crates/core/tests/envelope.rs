use acta_core::envelope::{Clock, Event};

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
    assert_eq!(e.seq, 123);
    assert_eq!(e.r#type, "delivery");
    assert_eq!(
        e.clock,
        Some(Clock {
            period: 1,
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
