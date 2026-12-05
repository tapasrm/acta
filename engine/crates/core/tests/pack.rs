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

struct Counter;
impl acta_core::pack::Pack for Counter {
    fn init(
        &self,
        _cfg: &serde_json::Value,
    ) -> Result<serde_json::Value, acta_core::error::EngineError> {
        Ok(serde_json::json!({"n": 0}))
    }
    fn validate(
        &self,
        _s: &serde_json::Value,
        e: &serde_json::Value,
    ) -> Result<(), acta_core::error::RuleError> {
        if e["type"] == "add" {
            Ok(())
        } else {
            Err(acta_core::error::RuleError {
                code: "E_BAD_TYPE".into(),
                message: "unknown type".into(),
                field: Some("type".into()),
            })
        }
    }
    fn apply(&self, s: &serde_json::Value, e: &serde_json::Value) -> serde_json::Value {
        let n = s["n"].as_i64().unwrap() + e["payload"]["by"].as_i64().unwrap();
        serde_json::json!({"n": n})
    }
    fn views(&self, s: &serde_json::Value) -> serde_json::Value {
        serde_json::json!({"n": s["n"]})
    }
}

#[test]
fn pack_handle_runs_init_validate_apply_views() {
    use acta_core::pack::{register_pack, registry_handle, PackHandle};
    register_pack(PackId("test_counter".into()), PackHandle::new(Counter));
    let h = registry_handle(PackId("test_counter".into())).unwrap();
    let mut s = h.init(&serde_json::json!({})).unwrap();
    let e = serde_json::json!({"type": "add", "payload": {"by": 3}});
    h.validate(&s, &e).unwrap();
    s = h.apply(&s, &e);
    assert_eq!(h.views(&s)["n"], 3);
    assert!(h
        .validate(&s, &serde_json::json!({"type": "nope"}))
        .is_err());
}

#[test]
fn register_description_keeps_attached_handle() {
    use acta_core::pack::{register_pack, registry_handle, PackHandle};
    register_pack(PackId("keep_handle".into()), PackHandle::new(Counter));
    register(PackDescription {
        id: PackId("keep_handle".into()),
        event_types: vec!["add".into()],
        config_schema: serde_json::json!({}),
        state_schema: serde_json::json!({"type": "object"}),
    });
    assert!(registry_handle(PackId("keep_handle".into())).is_ok());
    assert_eq!(
        describe(PackId("keep_handle".into())).unwrap().event_types,
        vec!["add".to_string()]
    );
}

#[test]
fn registry_handle_unknown_pack_errors() {
    use acta_core::pack::registry_handle;
    let err = registry_handle(PackId("ghost".into())).unwrap_err();
    assert_eq!(err.to_string(), "unknown pack: ghost");
}
