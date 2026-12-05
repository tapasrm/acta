#[test]
fn envelope_schema_matches_spec_6_1() {
    let s = acta_core::schema::envelope_schema();
    assert_eq!(s["type"], "object");
    assert_eq!(s["properties"]["seq"]["type"], "integer");
    assert_eq!(s["properties"]["supersedes"]["type"], "string");
    assert_eq!(s["properties"]["clock"]["type"], "object");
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
    // schema_version pinned to 1 for now
    assert_eq!(s["properties"]["schema_version"]["const"], 1);
}
