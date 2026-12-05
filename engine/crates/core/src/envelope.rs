//! Event envelope (spec.md §6.1).

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::time::Timestamp;

/// Optional game clock attached to an event (spec §6.1: required by sports
/// with a game clock, ignored by others).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Clock {
    pub period: u32,
    pub seconds: u32,
}

/// Append-only event envelope. `id` is client-generated and acts as the
/// idempotency key; `seq` is server-assigned and contiguous per match.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Event {
    pub id: Uuid,
    pub match_id: Uuid,
    pub seq: u64,
    #[serde(rename = "type")]
    pub r#type: String,
    pub payload: serde_json::Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub clock: Option<Clock>,
    pub recorded_at: Timestamp,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub received_at: Option<Timestamp>,
    pub scorer_id: Uuid,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub supersedes: Option<Uuid>,
    pub schema_version: u32,
}
