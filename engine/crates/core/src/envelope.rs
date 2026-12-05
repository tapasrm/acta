//! Event envelope (spec.md §6.1).
//!
//! The typed envelope is strict so a stored fact can never be silently
//! altered on a round-trip (spec §4.1): unknown fields are rejected, not
//! dropped; `seq`, `clock.period` and `schema_version` are non-zero; the
//! payload is always a JSON object. `crate::schema::envelope_schema`
//! mirrors these rules for non-Rust consumers.

use std::num::{NonZeroU32, NonZeroU64};

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::time::Timestamp;

/// Optional game clock attached to an event (spec §6.1: required by sports
/// with a game clock, ignored by others).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Clock {
    pub period: NonZeroU32,
    pub seconds: u32,
}

/// Append-only event envelope. `id` is client-generated and acts as the
/// idempotency key; `seq` is server-assigned and contiguous per match
/// (`crate::runtime::MatchRuntime` assigns it on acceptance).
/// `schema_version` is the pack's payload schema version (ADR-006).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Event {
    pub id: Uuid,
    pub match_id: Uuid,
    pub seq: NonZeroU64,
    #[serde(rename = "type")]
    pub r#type: String,
    pub payload: serde_json::Map<String, serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub clock: Option<Clock>,
    pub recorded_at: Timestamp,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub received_at: Option<Timestamp>,
    pub scorer_id: Uuid,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub supersedes: Option<Uuid>,
    pub schema_version: NonZeroU32,
}
