use acta_core::pack::{describe, register, PackDescription, PackId};

#[test]
fn registry_describes_registered_pack() {
    let d = describe(PackId("toy".into())).expect("built-in toy pack registered");
    assert_eq!(d.id.0, "toy");
    assert_eq!(d.event_types.len(), 0);
}

#[test]
fn unknown_pack_returns_error() {
    let err = describe(PackId("nope".into())).unwrap_err();
    assert_eq!(err.to_string(), "unknown pack: nope");
}

#[test]
fn register_then_describe_round_trips() {
    let desc = PackDescription {
        id: PackId("probe".into()),
        event_types: vec!["probe_event".into()],
        config_schema: serde_json::json!({}),
        state_schema: serde_json::json!({"type": "object"}),
    };
    register(desc.clone());
    let d = describe(PackId("probe".into())).unwrap();
    assert_eq!(d, desc);
}
