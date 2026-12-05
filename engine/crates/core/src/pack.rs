//! Pack registry (plan-engine §3, type-erased over JSON).
//!
//! M0 ships only the registry and `describe()`; the full `Pack` trait
//! (init/validate/apply/views) lands in Phase 1 with the toy pack so its
//! shape is forced by a real consumer rather than guessed.

use crate::error::EngineError;
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};

/// Stable identifier for a sport pack (e.g. `cricket`, `football`).
#[derive(Debug, Clone, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub struct PackId(pub String);

/// Static description of a pack: its event types and config/state schemas.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PackDescription {
    pub id: PackId,
    pub event_types: Vec<String>,
    pub config_schema: serde_json::Value,
    pub state_schema: serde_json::Value,
}

fn registry() -> &'static Mutex<HashMap<String, PackDescription>> {
    static REGISTRY: OnceLock<Mutex<HashMap<String, PackDescription>>> = OnceLock::new();
    REGISTRY.get_or_init(|| {
        let mut m = HashMap::new();
        // Built-in placeholder pack used by Phase 1's conformance suite.
        m.insert(
            "toy".into(),
            PackDescription {
                id: PackId("toy".into()),
                event_types: vec![],
                config_schema: serde_json::json!({}),
                state_schema: serde_json::json!({"type": "object"}),
            },
        );
        Mutex::new(m)
    })
}

/// Register (or replace) a pack description.
pub fn register(desc: PackDescription) {
    registry()
        .lock()
        .expect("pack registry poisoned")
        .insert(desc.id.0.clone(), desc);
}

/// Look up a pack description by id, or fail with `EngineError::UnknownPack`.
pub fn describe(id: PackId) -> Result<PackDescription, EngineError> {
    registry()
        .lock()
        .expect("pack registry poisoned")
        .get(&id.0)
        .cloned()
        .ok_or(EngineError::UnknownPack(id.0))
}
