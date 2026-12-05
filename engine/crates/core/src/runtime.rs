//! Replay and ingest runtime (plan-engine §3; ADR-007, amends ADR-108).
//!
//! [`MatchRuntime`] holds one match's canonical log and folded pack state.
//! [`MatchRuntime::ingest`] validates one incoming event against that
//! state and returns an [`Outcome`] (spec §8 step 3). Accepted events get
//! the next contiguous `seq` and are stored in canonical envelope form.
//!
//! Corrections are generic, not per pack (spec §4.1):
//!
//! - `supersedes: Some(t)` names an *earlier, accepted, uncorrected,
//!   non-void* event `t`. Anything else is `E_CORRECTION_TARGET` or
//!   `E_ALREADY_CORRECTED`.
//! - A `type: "void"` event (must carry `supersedes`) excludes `t`; the
//!   void itself is never shown to the pack.
//! - Any other event with `supersedes` excludes `t` and is applied by the
//!   pack at its own log position.
//! - A correction is accepted only if the log, refolded without `t`, still
//!   validates; otherwise `E_CORRECTION_CONFLICT` (or the pack's own error
//!   if the superseding event itself is invalid). Rejected corrections
//!   never exclude anything.
//!
//! [`replay`] / [`MatchRuntime::from_log`] rebuild state from a stored log
//! and enforce the same rules plus `seq == position + 1`. For any log
//! produced by ingest, replay returns exactly the ingested state
//! (spec §10; checked by the conformance suite).

use crate::envelope::Event;
use crate::error::{codes, EngineError, RuleError};
use crate::pack::PackHandle;
use serde::Serialize;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

/// Reserved event type for voids, handled by the core for every pack.
pub const VOID: &str = "void";

/// Per-event ingest result (spec §8 step 3).
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum Outcome {
    /// Appended to the canonical log at `seq`.
    Accepted { seq: u64 },
    /// Same `id` already accepted at `seq`; nothing changed (§6.1).
    Duplicate { seq: u64 },
    /// Not appended; state unchanged. Must be surfaced to the scorer.
    Rejected { error: RuleError },
}

/// Canonical state of one match: its accepted log plus folded pack state.
/// Long-lived on the server (one per match process) and on device.
#[derive(Debug, Clone)]
pub struct MatchRuntime {
    pack: PackHandle,
    match_id: Uuid,
    initial: Value,
    state: Value,
    log: Vec<Value>,
    seqs: HashMap<Uuid, u64>,
    /// Seqs of voided or superseded events.
    excluded: HashSet<u64>,
}

/// Rebuild final state from a stored canonical log (match id taken from
/// the first event). See [`MatchRuntime::from_log`].
pub fn replay(h: &PackHandle, cfg: &Value, events: &[Value]) -> Result<Value, EngineError> {
    let Some(first) = events.first() else {
        return h.init(cfg);
    };
    let match_id = first["match_id"]
        .as_str()
        .and_then(|s| Uuid::parse_str(s).ok())
        .ok_or_else(|| {
            rule_at(
                codes::E_BAD_ENVELOPE,
                "match_id is not a UUID".into(),
                Some("match_id"),
            )
        })?;
    Ok(MatchRuntime::from_log(h.clone(), match_id, cfg.clone(), events)?.state)
}

impl MatchRuntime {
    /// Empty match: `init(config)` with no events.
    pub fn new(pack: PackHandle, match_id: Uuid, config: Value) -> Result<Self, EngineError> {
        let initial = pack.init(&config)?;
        Ok(Self {
            pack,
            match_id,
            state: initial.clone(),
            initial,
            log: Vec::new(),
            seqs: HashMap::new(),
            excluded: HashSet::new(),
        })
    }

    /// Rebuild from a stored canonical log. `Err` if any event's `seq` is
    /// not its position + 1, an envelope is invalid, an id repeats, a
    /// correction target is invalid, or the pack rejects the folded log.
    pub fn from_log(
        pack: PackHandle,
        match_id: Uuid,
        config: Value,
        log: &[Value],
    ) -> Result<Self, EngineError> {
        let mut rt = Self::new(pack, match_id, config)?;
        for (i, raw) in log.iter().enumerate() {
            let seq = i as u64 + 1;
            if raw.get("seq") != Some(&Value::from(seq)) {
                return Err(rule_at(
                    codes::E_SEQ,
                    format!(
                        "expected seq {seq}, got {}",
                        raw.get("seq").unwrap_or(&Value::Null)
                    ),
                    Some("seq"),
                )
                .into());
            }
            let (event, canonical) = rt.check_envelope(raw, seq)?;
            if rt.seqs.contains_key(&event.id) {
                return Err(rule_at(
                    codes::E_DUPLICATE_ID,
                    format!("duplicate event id {}", event.id),
                    Some("id"),
                )
                .into());
            }
            if let Some(target) = event.supersedes {
                let tseq = rt.correction_target(target)?;
                rt.excluded.insert(tseq);
            }
            rt.seqs.insert(event.id, seq);
            rt.log.push(canonical);
        }
        rt.state = rt.fold(None).map_err(|(_, e)| EngineError::Rule(e))?;
        Ok(rt)
    }

    pub fn match_id(&self) -> Uuid {
        self.match_id
    }

    /// Current pack state.
    pub fn state(&self) -> &Value {
        &self.state
    }

    /// Accepted events in canonical order; `log()[i]["seq"] == i + 1`.
    pub fn log(&self) -> &[Value] {
        &self.log
    }

    pub fn views(&self) -> Value {
        self.pack.views(&self.state)
    }

    /// Ingest `events` in order, returning one outcome per event.
    pub fn apply_batch(&mut self, events: &[Value]) -> Vec<Outcome> {
        events.iter().map(|e| self.ingest(e)).collect()
    }

    /// Ingest one event against the current canonical state. Any `seq` on
    /// the incoming event is ignored; the runtime assigns it.
    pub fn ingest(&mut self, raw: &Value) -> Outcome {
        match self.try_ingest(raw) {
            Ok(outcome) => outcome,
            Err(error) => Outcome::Rejected { error },
        }
    }

    fn try_ingest(&mut self, raw: &Value) -> Result<Outcome, RuleError> {
        if let Some(prev) = self.accepted_seq(raw) {
            if self.same_fact(raw, prev) {
                return Ok(Outcome::Duplicate { seq: prev });
            }
            return Err(rule_at(
                codes::E_ID_CONFLICT,
                format!("id already accepted at seq {prev} with different content"),
                Some("id"),
            ));
        }
        let seq = self.log.len() as u64 + 1;
        let (event, canonical) = self.check_envelope(raw, seq)?;
        match event.supersedes {
            None => {
                self.pack.validate(&self.state, &canonical)?;
                self.state = self.pack.apply(&self.state, &canonical);
            }
            Some(target) => {
                let tseq = self.correction_target(target)?;
                self.excluded.insert(tseq);
                let extra = (event.r#type != VOID).then_some(&canonical);
                match self.fold(extra) {
                    Ok(state) => self.state = state,
                    Err((failed, error)) => {
                        self.excluded.remove(&tseq);
                        return Err(match failed {
                            None => error,
                            Some(s) => rule_at(
                                codes::E_CORRECTION_CONFLICT,
                                format!(
                                    "correction would invalidate event {} (seq {s}): {}",
                                    self.log[(s - 1) as usize]["id"].as_str().unwrap_or("?"),
                                    error
                                ),
                                Some("supersedes"),
                            ),
                        });
                    }
                }
            }
        }
        self.seqs.insert(event.id, seq);
        self.log.push(canonical);
        Ok(Outcome::Accepted { seq })
    }

    /// Fold the log (minus excluded events and voids) from the initial
    /// state, then `extra` if given. On failure returns the failing event's
    /// seq (`None` for `extra`) and the pack's error.
    fn fold(&self, extra: Option<&Value>) -> Result<Value, (Option<u64>, RuleError)> {
        let mut state = self.initial.clone();
        for (i, e) in self.log.iter().enumerate() {
            let seq = i as u64 + 1;
            if self.excluded.contains(&seq) || e["type"] == VOID {
                continue;
            }
            self.pack
                .validate(&state, e)
                .map_err(|err| (Some(seq), err))?;
            state = self.pack.apply(&state, e);
        }
        if let Some(e) = extra {
            self.pack.validate(&state, e).map_err(|err| (None, err))?;
            state = self.pack.apply(&state, e);
        }
        Ok(state)
    }

    /// Seq of a valid correction target: accepted, not yet corrected, not
    /// a void.
    fn correction_target(&self, target: Uuid) -> Result<u64, RuleError> {
        let bad = |msg: String| rule_at(codes::E_CORRECTION_TARGET, msg, Some("supersedes"));
        let Some(&tseq) = self.seqs.get(&target) else {
            return Err(bad(format!("no earlier accepted event {target}")));
        };
        if self.excluded.contains(&tseq) {
            return Err(rule_at(
                codes::E_ALREADY_CORRECTED,
                format!("event {target} was already voided or superseded"),
                Some("supersedes"),
            ));
        }
        if self.log[(tseq - 1) as usize]["type"] == VOID {
            return Err(bad(format!(
                "event {target} is a void; voids cannot be corrected"
            )));
        }
        Ok(tseq)
    }

    /// Seq of an accepted event sharing `raw`'s id, if any.
    fn accepted_seq(&self, raw: &Value) -> Option<u64> {
        let id = Uuid::parse_str(raw.get("id")?.as_str()?).ok()?;
        self.seqs.get(&id).copied()
    }

    /// Whether `raw` is a retry of the event accepted at `seq`. Fields the
    /// sender doesn't own (`seq`, `received_at`) are ignored.
    fn same_fact(&self, raw: &Value, seq: u64) -> bool {
        let Ok((_, mut incoming)) = self.check_envelope(raw, seq) else {
            return false;
        };
        let mut stored = self.log[(seq - 1) as usize].clone();
        for v in [&mut incoming, &mut stored] {
            if let Some(obj) = v.as_object_mut() {
                obj.remove("received_at");
            }
        }
        incoming == stored
    }

    /// Parse `raw` as an envelope at `seq` and return it with its canonical
    /// JSON form (the form stored in the log and passed to the pack).
    fn check_envelope(&self, raw: &Value, seq: u64) -> Result<(Event, Value), RuleError> {
        let mut v = raw.clone();
        let Some(obj) = v.as_object_mut() else {
            return Err(rule_at(
                codes::E_BAD_ENVELOPE,
                "event must be a JSON object".into(),
                None,
            ));
        };
        obj.insert("seq".into(), seq.into());
        let event: Event = serde_json::from_value(v)
            .map_err(|e| rule_at(codes::E_BAD_ENVELOPE, e.to_string(), None))?;
        if event.r#type.is_empty() {
            return Err(rule_at(
                codes::E_BAD_ENVELOPE,
                "type must not be empty".into(),
                Some("type"),
            ));
        }
        if event.match_id != self.match_id {
            return Err(rule_at(
                codes::E_MATCH_MISMATCH,
                format!(
                    "event is for match {}, not {}",
                    event.match_id, self.match_id
                ),
                Some("match_id"),
            ));
        }
        match event.supersedes {
            None if event.r#type == VOID => {
                return Err(rule_at(
                    codes::E_CORRECTION_TARGET,
                    "a void must name its target in supersedes".into(),
                    Some("supersedes"),
                ));
            }
            Some(t) if t == event.id => {
                return Err(rule_at(
                    codes::E_CORRECTION_TARGET,
                    "an event cannot supersede itself".into(),
                    Some("supersedes"),
                ));
            }
            _ => {}
        }
        let canonical = serde_json::to_value(&event).expect("envelope always serializes");
        Ok((event, canonical))
    }
}

fn rule_at(code: &str, message: String, field: Option<&str>) -> RuleError {
    RuleError {
        code: code.into(),
        message,
        field: field.map(String::from),
    }
}
