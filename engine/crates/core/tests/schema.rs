use serde_json::json;

#[test]
fn envelope_schema_matches_spec_6_1() {
    let s = acta_core::schema::envelope_schema();
    assert_eq!(s["type"], "object");
    assert_eq!(s["properties"]["seq"]["type"], "integer");
    assert_eq!(s["properties"]["clock"]["type"], json!(["object", "null"]));
    // required = exactly the non-optional envelope fields
    let req = s["required"].as_array().unwrap();
    let mut names: Vec<&str> = req.iter().map(|v| v.as_str().unwrap()).collect();
    names.sort();
    assert_eq!(
        names,
        vec![
            "id",
            "match_id",
            "payload",
            "recorded_at",
            "schema_version",
            "scorer_id",
            "seq",
            "type"
        ]
    );
}

fn prop<'a>(s: &'a serde_json::Value, name: &str) -> &'a serde_json::Value {
    &s["properties"][name]
}

#[test]
fn optional_fields_are_nullable_like_the_rust_type() {
    let s = acta_core::schema::envelope_schema();
    for name in ["supersedes", "received_at", "clock"] {
        let types = prop(&s, name)["type"].as_array().unwrap().clone();
        assert!(types.contains(&"null".into()), "{name} must allow null");
    }
    assert_eq!(prop(&s, "supersedes")["format"], "uuid");
}

#[test]
fn numeric_minimums_match_the_rust_nonzero_types() {
    let s = acta_core::schema::envelope_schema();
    assert_eq!(prop(&s, "seq")["minimum"], 1);
    assert_eq!(prop(&s, "schema_version")["type"], "integer");
    assert_eq!(prop(&s, "schema_version")["minimum"], 1);
    assert!(prop(&s, "schema_version").get("const").is_none());
    assert_eq!(prop(&s, "clock")["properties"]["period"]["minimum"], 1);
}

#[test]
fn unknown_fields_are_disallowed_like_the_rust_type() {
    let s = acta_core::schema::envelope_schema();
    assert_eq!(s["additionalProperties"], false);
    assert_eq!(prop(&s, "clock")["additionalProperties"], false);
}

#[test]
fn schema_lists_exactly_the_rust_envelope_fields() {
    let s = acta_core::schema::envelope_schema();
    let mut names: Vec<String> = s["properties"]
        .as_object()
        .unwrap()
        .keys()
        .cloned()
        .collect();
    names.sort();
    // Serialize an Event with every optional field set and compare keys.
    let raw = r#"{"id":"f47ac10b-58cc-4372-a567-0e02b2c3d479","match_id":"0a1b2c3d-4e5f-6789-abcd-ef0123456789","seq":1,"type":"x","payload":{},"clock":{"period":1,"seconds":0},"recorded_at":"2026-01-01T00:00:00Z","received_at":"2026-01-01T00:00:01Z","scorer_id":"11111111-1111-1111-1111-111111111111","supersedes":"f47ac10b-58cc-4372-a567-0e02b2c3d470","schema_version":1}"#;
    let e: acta_core::envelope::Event = serde_json::from_str(raw).unwrap();
    let v = serde_json::to_value(&e).unwrap();
    let mut rust: Vec<String> = v.as_object().unwrap().keys().cloned().collect();
    rust.sort();
    assert_eq!(names, rust);
}
