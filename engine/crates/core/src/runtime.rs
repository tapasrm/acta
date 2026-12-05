//! Replay runtime (plan-engine §3): `replay` and `apply_batch`.
//!
//! Both fold events over `init`, validating then applying. Correction
//! semantics are generic, not per-pack (spec §4.1):
//!
//! - An event with `type == "void"` is consumed by the core: it is never
//!   applied, and the event named by its `supersedes` field is excluded.
//! - Any other event with `supersedes: Some(id)` also excludes `id` from
//!   replay; the superseding event itself applies (correction = new fact).
//! - Voids are matched by id across the whole log, so a void may appear
//!   after its target (server order defines canonical order).
//!
//! Replay is deterministic: same log + config → identical state JSON
//! (spec §10). Duplicate ids are rejected (idempotency, spec §6.1).

use crate::error::{EngineError, RuleError};
use crate::pack::PackHandle;
use serde_json::Value;
use std::collections::HashSet;

fn rule(code: &str, message: String, field: &str) -> RuleError {
    RuleError {
        code: code.into(),
        message,
        field: Some(field.into()),
    }
}

fn event_id(e: &Value) -> Result<&str, EngineError> {
    e["id"]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| EngineError::Rule(rule("E_BAD_ENVELOPE", "event missing id".into(), "id")))
}

/// Ids excluded from replay: targets of void events and of superseding events.
fn excluded_ids(events: &[Value]) -> HashSet<String> {
    events
        .iter()
        .filter_map(|e| e["supersedes"].as_str())
        .map(String::from)
        .collect()
}

fn should_skip(e: &Value, excluded: &HashSet<String>) -> bool {
    e["type"] == "void" || e["id"].as_str().is_some_and(|id| excluded.contains(id))
}

/// Fold `events` over `init`, returning the final state.
///
/// `Err` if config is invalid, an event id is missing/duplicated, or a
/// non-void event fails pack validation (a log can't contain rejected
/// events; use `apply_batch` for tolerant ingest).
pub fn replay(h: &PackHandle, cfg: &Value, events: &[Value]) -> Result<Value, EngineError> {
    let excluded = excluded_ids(events);
    let mut state = h.init(cfg)?;
    let mut seen: HashSet<String> = HashSet::new();
    for e in events {
        let id = event_id(e)?;
        if !seen.insert(id.to_string()) {
            return Err(EngineError::Rule(rule(
                "E_DUPLICATE_ID",
                format!("duplicate event id {id}"),
                "id",
            )));
        }
        if should_skip(e, &excluded) {
            continue;
        }
        h.validate(&state, e)?;
        state = h.apply(&state, e);
    }
    Ok(state)
}

/// Apply a batch tolerantly: per-event outcomes are returned in order and
/// invalid events never mutate state (spec §8 step 3). Duplicate ids and
/// voided/superseded events come back `Ok` (accepted, no state change).
pub fn apply_batch(
    h: &PackHandle,
    cfg: &Value,
    events: &[Value],
) -> Result<(Value, Vec<Result<(), RuleError>>), EngineError> {
    let excluded = excluded_ids(events);
    let mut state = h.init(cfg)?;
    let mut seen: HashSet<String> = HashSet::new();
    let mut results = Vec::with_capacity(events.len());
    for e in events {
        let id = match event_id(e) {
            Ok(id) => id,
            Err(_) => {
                results.push(Err(rule("E_BAD_ENVELOPE", "event missing id".into(), "id")));
                continue;
            }
        };
        if !seen.insert(id.to_string()) {
            results.push(Err(rule(
                "E_DUPLICATE_ID",
                format!("duplicate event id {id}"),
                "id",
            )));
            continue;
        }
        if should_skip(e, &excluded) {
            results.push(Ok(()));
            continue;
        }
        match h.validate(&state, e) {
            Ok(()) => {
                state = h.apply(&state, e);
                results.push(Ok(()));
            }
            Err(err) => results.push(Err(err)),
        }
    }
    Ok((state, results))
}
