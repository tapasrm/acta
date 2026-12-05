//! Canonical JSON (spec §10: replay reproduces identical state
//! byte-for-byte; ADR-002, ADR-005).
//!
//! `to_canonical_string` sorts object keys lexicographically at every
//! level and emits no whitespace. It does not depend on `serde_json`'s map
//! implementation, so enabling `preserve_order` anywhere in the dependency
//! graph cannot change the bytes. `find_float` locates non-integer
//! numbers, which ADR-005 forbids in pack state and views.

use serde_json::Value;

/// Serialize `v` with recursively sorted keys and no whitespace.
pub fn to_canonical_string(v: &Value) -> String {
    let mut out = String::new();
    write(v, &mut out);
    out
}

fn write(v: &Value, out: &mut String) {
    match v {
        Value::Object(map) => {
            let mut entries: Vec<(&String, &Value)> = map.iter().collect();
            entries.sort_by(|a, b| a.0.cmp(b.0));
            out.push('{');
            for (i, (k, v)) in entries.into_iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                out.push_str(&Value::String(k.clone()).to_string());
                out.push(':');
                write(v, out);
            }
            out.push('}');
        }
        Value::Array(items) => {
            out.push('[');
            for (i, v) in items.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write(v, out);
            }
            out.push(']');
        }
        scalar => out.push_str(&scalar.to_string()),
    }
}

/// JSON Pointer (RFC 6901) to the first non-integer number in `v`, if any.
pub fn find_float(v: &Value) -> Option<String> {
    match v {
        Value::Number(n) if !(n.is_i64() || n.is_u64()) => Some(String::new()),
        Value::Object(map) => map
            .iter()
            .find_map(|(k, v)| find_float(v).map(|rest| format!("/{}{rest}", escape_pointer(k)))),
        Value::Array(items) => items
            .iter()
            .enumerate()
            .find_map(|(i, v)| find_float(v).map(|rest| format!("/{i}{rest}"))),
        _ => None,
    }
}

fn escape_pointer(key: &str) -> String {
    key.replace('~', "~0").replace('/', "~1")
}
