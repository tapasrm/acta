//! Clocked toy pack — a deliberately football-shaped sport (periods,
//! game clock) so the engine abstraction is tested against more than
//! cricket semantics (plan-engine §6 risk). Pure per `Pack` contract:
//! config and state live in JSON; no I/O, no clocks, no randomness.

use acta_core::error::{EngineError, RuleError};
use acta_core::pack::Pack;
use serde_json::{json, Value};

pub struct ToyPack;

fn rule(code: &str, message: &str, field: &str) -> RuleError {
    RuleError {
        code: code.into(),
        message: message.into(),
        field: Some(field.into()),
    }
}

impl Pack for ToyPack {
    fn init(&self, cfg: &Value) -> Result<Value, EngineError> {
        let periods = cfg["periods"].as_u64().unwrap_or(0);
        let period_seconds = cfg["period_seconds"].as_u64().unwrap_or(0);
        if periods < 1 || period_seconds < 1 {
            return Err(EngineError::InvalidConfig(format!(
                "periods and period_seconds must be >= 1, got {cfg}"
            )));
        }
        Ok(json!({
            "periods": periods,
            "period_seconds": period_seconds,
            "period": 1,
            "seconds_in_period": 0,
            "ticks": 0,
            "period_over": false,
            "match_over": false,
        }))
    }

    fn validate(&self, s: &Value, e: &Value) -> Result<(), RuleError> {
        match e["type"].as_str() {
            Some("tick") => {}
            _ => return Err(rule("E_BAD_TYPE", "unknown event type", "type")),
        }
        if s["match_over"].as_bool().unwrap_or(false) {
            return Err(rule("E_MATCH_OVER", "match is over", "type"));
        }
        if s["period_over"].as_bool().unwrap_or(false) {
            return Err(rule("E_PERIOD_OVER", "period is over", "type"));
        }
        let max = s["period_seconds"].as_u64().unwrap_or(0);
        let secs = e["payload"]["seconds"].as_u64().unwrap_or(0);
        if secs < 1 || secs > max {
            return Err(rule(
                "E_TICK_RANGE",
                &format!("tick seconds must be 1..={max}, got {secs}"),
                "payload.seconds",
            ));
        }
        Ok(())
    }

    fn apply(&self, s: &Value, e: &Value) -> Value {
        let secs = e["payload"]["seconds"].as_u64().unwrap_or(0);
        let max = s["period_seconds"].as_u64().unwrap_or(0);
        let periods = s["periods"].as_u64().unwrap_or(1);
        let mut next = s.clone();
        next["ticks"] = json!(s["ticks"].as_u64().unwrap_or(0) + 1);
        let in_period = s["seconds_in_period"].as_u64().unwrap_or(0) + secs;
        if in_period >= max {
            if s["period"].as_u64().unwrap_or(1) >= periods {
                next["seconds_in_period"] = json!(max);
                next["period_over"] = json!(true);
                next["match_over"] = json!(true);
            } else {
                next["period"] = json!(s["period"].as_u64().unwrap_or(1) + 1);
                next["seconds_in_period"] = json!(0);
                next["period_over"] = json!(false);
            }
        } else {
            next["seconds_in_period"] = json!(in_period);
        }
        next
    }

    fn views(&self, s: &Value) -> Value {
        json!({
            "score": s,
            "summary": { "ticks": s["ticks"] },
        })
    }
}

/// Build a valid toy match log from a seed (deterministic for tests).
pub fn sample_log(seed: u64) -> Vec<Value> {
    let mut state = ToyPack
        .init(&json!({"periods": 2, "period_seconds": 30}))
        .expect("static config valid");
    let mut x = seed.wrapping_add(0x9E37_79B9_7F4A_7C15);
    let mut events = Vec::new();
    let mut seq = 0u64;
    for _ in 0..60 {
        if state["match_over"].as_bool().unwrap_or(false) {
            break;
        }
        x = x
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        let max = state["period_seconds"].as_u64().unwrap_or(1);
        let secs = 1 + (x >> 33) % max;
        seq += 1;
        let e = json!({
            "id": uuid::Uuid::from_u128((u128::from(seed) << 64) | u128::from(seq)).to_string(),
            "match_id": "0a1b2c3d-4e5f-6789-abcd-ef0123456789",
            "seq": seq,
            "type": "tick",
            "payload": {"seconds": secs},
            "recorded_at": "2026-12-05T10:00:00+05:30",
            "scorer_id": "11111111-1111-1111-1111-111111111111",
            "schema_version": 1
        });
        state = ToyPack.apply(&state, &e);
        events.push(e);
    }
    events
}
