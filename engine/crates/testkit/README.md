# acta-testkit

Conformance suite v1 and the clocked toy pack. Every sport pack must pass
the suite (spec §4.5).

## Running conformance against a pack

```rust
use acta_core::pack::PackHandle;
use acta_testkit::conformance::run_suite_seeds;

let handle = PackHandle::new(MyPack);
let cfg = serde_json::json!({"periods": 2, "period_seconds": 2700});
let report = run_suite_seeds(&handle, &cfg, 0..25, my_sample_log);
assert!(report.is_ok(), "{:?}", report.failures());
```

A sample-log generator must produce *valid* client-side events for the
pack config: UUID `id`/`match_id`/`scorer_id`, RFC3339 `recorded_at`, one
match. Any `seq` is ignored (the runtime assigns it). The suite checks:

- ingest — every sample event is `Accepted` with `seq == position + 1`
- numeric policy — no float in state or views after any event (ADR-005)
- determinism — replay twice → byte-identical canonical JSON, equal to the
  ingested state
- prefix — `replay(log[..k])` equals the ingested state after k events
- idempotency — re-sent events are `Duplicate` with no state change; reused
  id with new content is `E_ID_CONFLICT`; replay rejects repeated ids
- void / supersede equivalence — correcting event `t` matches a reference
  fold of the log without `t` (plus the replacement, for supersede), which
  keeps original `seq`s, or both are invalid

## Toy pack

`toy::ToyPack` is a deliberately football-shaped sport (periods + game
clock) used by the suite and by `sample_log(seed)`. It exists to prove the
engine abstraction before cricket assumptions land.