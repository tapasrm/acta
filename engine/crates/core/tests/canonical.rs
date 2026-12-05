use acta_core::canonical::{find_float, to_canonical_string};
use serde_json::json;

#[test]
fn keys_are_sorted_recursively_without_whitespace() {
    let v = json!({"b": 1, "a": {"z": [3, {"y": 1, "x": 2}], "c": "é\n"}});
    assert_eq!(
        to_canonical_string(&v),
        r#"{"a":{"c":"é\n","z":[3,{"x":2,"y":1}]},"b":1}"#
    );
}

#[test]
fn canonical_form_is_independent_of_insertion_order() {
    let mut a = serde_json::Map::new();
    a.insert("x".into(), json!(1));
    a.insert("a".into(), json!(2));
    let mut b = serde_json::Map::new();
    b.insert("a".into(), json!(2));
    b.insert("x".into(), json!(1));
    assert_eq!(
        to_canonical_string(&a.into()),
        to_canonical_string(&b.into())
    );
}

#[test]
fn integers_are_not_floats() {
    assert_eq!(find_float(&json!({"a": [0, -7, u64::MAX, i64::MIN]})), None);
}

#[test]
fn float_is_reported_with_json_pointer_path() {
    let v = json!({"ok": 1, "team": [{"rr": 7}, {"rr": 7.5}]});
    assert_eq!(find_float(&v), Some("/team/1/rr".to_string()));
    assert_eq!(find_float(&json!(1.0)), Some(String::new()));
    assert_eq!(find_float(&json!({"a/b": 0.5})), Some("/a~1b".to_string()));
}
