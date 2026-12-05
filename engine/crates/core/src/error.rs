//! Error taxonomy with stable, documented codes (plan-engine Phase 0).

use serde::{Deserialize, Serialize};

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
