use acta_core::error::{EngineError, RuleError};

#[test]
fn rule_error_serializes_with_stable_shape() {
    let e = RuleError {
        code: "E_DELIVERY".into(),
        message: "illegal ball".into(),
        field: Some("payload.bowler".into()),
    };
    let j = serde_json::to_value(&e).unwrap();
    assert_eq!(j["code"], "E_DELIVERY");
    assert_eq!(j["message"], "illegal ball");
    assert_eq!(j["field"], "payload.bowler");
}

#[test]
fn rule_error_field_omitted_when_none() {
    let e = RuleError {
        code: "E_OVER".into(),
        message: "over limit".into(),
        field: None,
    };
    let j = serde_json::to_value(&e).unwrap();
    assert!(j.get("field").is_none());
}

#[test]
fn engine_error_display_is_stable() {
    let e = EngineError::UnknownPack("cricket".into());
    assert_eq!(e.to_string(), "unknown pack: cricket");
}
