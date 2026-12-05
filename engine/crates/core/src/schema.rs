//! JSON Schema (draft-07 style) for the event envelope, exported for
//! consumers and generated TypeScript types later (plan-engine Phase 3).
//! Mirrors spec.md §6.1 exactly.

use serde_json::{json, Value};

/// JSON Schema for the event envelope. Hand-maintained; kept in sync with
/// `crate::envelope::Event` by `tests/schema.rs` (nullability, minimums,
/// `additionalProperties: false`). `schema_version` is the pack's payload
/// schema version (ADR-006), so it is not pinned here.
pub fn envelope_schema() -> Value {
    let uuid = json!({ "type": "string", "format": "uuid" });
    let date_time = json!({ "type": "string", "format": "date-time" });
    json!({
        "$schema": "http://json-schema.org/draft-07/schema#",
        "$id": "https://acta.dev/schemas/envelope-1.json",
        "title": "Event envelope",
        "type": "object",
        "additionalProperties": false,
        "required": [
            "id", "match_id", "seq", "type", "payload",
            "recorded_at", "scorer_id", "schema_version"
        ],
        "properties": {
            "id": uuid,
            "match_id": uuid,
            "seq": { "type": "integer", "minimum": 1 },
            "type": { "type": "string", "minLength": 1 },
            "payload": { "type": "object" },
            "clock": {
                "type": ["object", "null"],
                "additionalProperties": false,
                "required": ["period", "seconds"],
                "properties": {
                    "period": { "type": "integer", "minimum": 1 },
                    "seconds": { "type": "integer", "minimum": 0 }
                }
            },
            "recorded_at": date_time,
            "received_at": { "type": ["string", "null"], "format": "date-time" },
            "scorer_id": uuid,
            "supersedes": { "type": ["string", "null"], "format": "uuid" },
            "schema_version": { "type": "integer", "minimum": 1 }
        }
    })
}
