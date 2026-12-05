use acta_core::error::{EngineError, RuleError};
use acta_core::pack::{Pack, PackHandle};
use acta_testkit::conformance::{run_suite, run_suite_seeds};
use acta_testkit::toy::{sample_log, ToyPack};
use serde_json::{json, Value};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;

#[test]
fn toy_pack_passes_conformance() {
    let h = PackHandle::new(ToyPack);
    let cfg = json!({"periods": 2, "period_seconds": 30});
    let r = run_suite_seeds(&h, &cfg, 0..25, sample_log);
    assert!(r.is_ok(), "{:?}", r.failures());
}

#[test]
fn conformance_catches_broken_pack() {
    let h = PackHandle::new(BrokenPack::default());
    let cfg = json!({});
    let r = run_suite_seeds(&h, &cfg, 0..5, sample_log);
    assert!(
        r.failures().len() >= 3,
        "expected >=3 failures, got {:?}",
        r.failures()
    );
}

#[test]
fn single_log_entry_point_runs() {
    let h = PackHandle::new(ToyPack);
    let cfg = json!({"periods": 2, "period_seconds": 30});
    let r = run_suite(&h, &cfg, &sample_log(7));
    assert!(r.is_ok(), "{:?}", r.failures());
}

/// Deliberately impure pack: `apply` reads a global counter, violating
/// determinism/prefix/void properties. Conformance must catch it.
#[derive(Default, Clone)]
struct BrokenPack {
    counter: Arc<AtomicU64>,
}

impl Pack for BrokenPack {
    fn init(&self, _cfg: &Value) -> Result<Value, EngineError> {
        Ok(json!({"n": 0, "c": 0}))
    }

    fn validate(&self, _s: &Value, _e: &Value) -> Result<(), RuleError> {
        Ok(())
    }

    fn apply(&self, s: &Value, _e: &Value) -> Value {
        let c = self.counter.fetch_add(1, Ordering::SeqCst);
        json!({"n": s["n"].as_u64().unwrap_or(0) + 1, "c": c})
    }

    fn views(&self, s: &Value) -> Value {
        s.clone()
    }
}
