//! Pack model and registry (plan-engine §3).
//!
//! The `Pack` trait is the sport-rules contract (spec §6.2): `init`,
//! `validate`, `apply`, `views`, all pure functions over JSON values
//! (ADR-002). `apply` assumes `validate` passed — it must never be
//! called on a rejected event. Implementations must have no I/O, no
//! clocks, no randomness, and no global state.

use crate::error::{EngineError, RuleError};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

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

/// Pure sport-rules contract. State and events are JSON values so one
/// contract covers every binding (WASM/FFI/NIF) and every pack (ADR-002).
pub trait Pack {
    fn init(&self, cfg: &serde_json::Value) -> Result<serde_json::Value, EngineError>;
    fn validate(&self, s: &serde_json::Value, e: &serde_json::Value) -> Result<(), RuleError>;
    /// Apply a validated event. Must not be called unless `validate` passed.
    fn apply(&self, s: &serde_json::Value, e: &serde_json::Value) -> serde_json::Value;
    fn views(&self, s: &serde_json::Value) -> serde_json::Value;
}

/// Cloneable handle to a pack implementation, type-erased over JSON.
#[derive(Clone)]
pub struct PackHandle(Arc<dyn Pack + Send + Sync>);

impl std::fmt::Debug for PackHandle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("PackHandle")
    }
}

impl PackHandle {
    pub fn new(pack: impl Pack + Send + Sync + 'static) -> Self {
        Self(Arc::new(pack))
    }

    pub fn init(&self, cfg: &serde_json::Value) -> Result<serde_json::Value, EngineError> {
        self.0.init(cfg)
    }

    pub fn validate(&self, s: &serde_json::Value, e: &serde_json::Value) -> Result<(), RuleError> {
        self.0.validate(s, e)
    }

    pub fn apply(&self, s: &serde_json::Value, e: &serde_json::Value) -> serde_json::Value {
        self.0.apply(s, e)
    }

    pub fn views(&self, s: &serde_json::Value) -> serde_json::Value {
        self.0.views(s)
    }
}

struct PackEntry {
    description: PackDescription,
    handle: Option<PackHandle>,
}

fn registry() -> &'static Mutex<HashMap<String, PackEntry>> {
    static REGISTRY: OnceLock<Mutex<HashMap<String, PackEntry>>> = OnceLock::new();
    REGISTRY.get_or_init(|| {
        let mut m = HashMap::new();
        // Built-in placeholder pack used by Phase 1's conformance suite.
        m.insert(
            "toy".into(),
            PackEntry {
                description: PackDescription {
                    id: PackId("toy".into()),
                    event_types: vec![],
                    config_schema: serde_json::json!({}),
                    state_schema: serde_json::json!({"type": "object"}),
                },
                handle: None,
            },
        );
        Mutex::new(m)
    })
}

/// Register (or replace) a pack's description. A handle already attached
/// with `register_pack` is kept.
pub fn register(desc: PackDescription) {
    let mut registry = registry().lock().expect("pack registry poisoned");
    match registry.get_mut(&desc.id.0) {
        Some(entry) => entry.description = desc,
        None => {
            registry.insert(
                desc.id.0.clone(),
                PackEntry {
                    description: desc,
                    handle: None,
                },
            );
        }
    }
}

/// Attach behavior to a pack id.
pub fn register_pack(id: PackId, handle: PackHandle) {
    let mut registry = registry().lock().expect("pack registry poisoned");
    let entry = registry.entry(id.0.clone()).or_insert_with(|| PackEntry {
        description: PackDescription {
            id,
            event_types: vec![],
            config_schema: serde_json::json!({}),
            state_schema: serde_json::json!({"type": "object"}),
        },
        handle: None,
    });
    entry.handle = Some(handle);
}

/// Look up a pack description by id, or fail with `EngineError::UnknownPack`.
pub fn describe(id: PackId) -> Result<PackDescription, EngineError> {
    registry()
        .lock()
        .expect("pack registry poisoned")
        .get(&id.0)
        .map(|entry| entry.description.clone())
        .ok_or(EngineError::UnknownPack(id.0))
}

/// Fetch a pack implementation by id, or fail if absent or metadata-only.
pub fn registry_handle(id: PackId) -> Result<PackHandle, EngineError> {
    registry()
        .lock()
        .expect("pack registry poisoned")
        .get(&id.0)
        .and_then(|entry| entry.handle.clone())
        .ok_or(EngineError::UnknownPack(id.0))
}
