//! Error taxonomy with stable, documented codes (plan-engine Phase 0).

use serde::{Deserialize, Serialize};

/// Stable error codes raised by the core runtime. Packs define their own
/// codes (e.g. `E_DELIVERY`); these are reserved for envelope, ordering,
/// idempotency and correction rules shared by every pack.
pub mod codes {
    /// Envelope fails to parse or violates an envelope rule (§6.1).
    pub const E_BAD_ENVELOPE: &str = "E_BAD_ENVELOPE";
    /// Event's `match_id` differs from the match being scored.
    pub const E_MATCH_MISMATCH: &str = "E_MATCH_MISMATCH";
    /// An accepted event already has this `id` but different content.
    pub const E_ID_CONFLICT: &str = "E_ID_CONFLICT";
    /// Replayed log: `seq` missing or not contiguous from 1.
    pub const E_SEQ: &str = "E_SEQ";
    /// Replayed log: the same `id` appears twice.
    pub const E_DUPLICATE_ID: &str = "E_DUPLICATE_ID";
    /// `supersedes` is missing (on a void), unknown, not earlier, the
    /// event itself, or names a void.
    pub const E_CORRECTION_TARGET: &str = "E_CORRECTION_TARGET";
    /// The `supersedes` target was already voided or superseded.
    pub const E_ALREADY_CORRECTED: &str = "E_ALREADY_CORRECTED";
    /// Applying the correction would make a later accepted event invalid.
    pub const E_CORRECTION_CONFLICT: &str = "E_CORRECTION_CONFLICT";
}

/// A rule violation raised by a pack's `validate`. `code` is stable and
/// machine-readable (e.g. `E_DELIVERY`); `field` points at the offending
/// envelope/payload path when known.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, thiserror::Error)]
#[error("{code}: {message}")]
pub struct RuleError {
    pub code: String,
    pub message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub field: Option<String>,
}

#[derive(Debug, thiserror::Error)]
pub enum EngineError {
    #[error("validation: {0}")]
    Rule(#[from] RuleError),
    #[error("unknown pack: {0}")]
    UnknownPack(String),
    #[error("invalid config: {0}")]
    InvalidConfig(String),
    #[error("deserialization: {0}")]
    Json(#[from] serde_json::Error),
}
