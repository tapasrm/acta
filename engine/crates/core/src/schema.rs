//! JSON Schema (draft-07 style) for the event envelope, exported for
//! consumers and generated TypeScript types later (plan-engine Phase 3).
//! Mirrors spec.md §6.1 exactly.

use serde_json::{json, Value};

/// JSON Schema for the event envelope. Hand-maintained; kept in sync with
/// `crate::envelope::Event` by `tests/schema.rs`.
pub fn envelope_schema() -> Value {
    json!({
        "$schema": "http://json-schema.org/draft-07/schema#",
        "$id": "https://acta.dev/schemas/envelope-1.json",
        "title": "Event envelope",
        "type": "object",
        "required": [
            "id", "match_id", "seq", "type", "payload",
            "recorded_at", "scorer_id", "schema_version"
        ],
        "properties": {
            "id": { "type": "string", "format": "uuid" },
            "match_id": { "type": "string", "format": "uuid" },
            "seq": { "type": "integer", "minimum": 1 },
            "type": { "type": "string" },
            "payload": { "type": "object" },
            "clock": {
                "type": "object",
                "required": ["period", "seconds"],
                "properties": {
                    "period": { "type": "integer", "minimum": 1 },
                    "seconds": { "type": "integer", "minimum": 0 }
                }
            },
            "recorded_at": { "type": "string", "format": "date-time" },
            "received_at": { "type": "string", "format": "date-time" },
            "scorer_id": { "type": "string", "format": "uuid" },
            "supersedes": { "type": "string", "format": "uuid" },
            "schema_version": { "const": 1 }
        }
    })
}
