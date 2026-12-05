# acta-testkit

Conformance suite v0 and the clocked toy pack. Every sport pack must pass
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

A sample-log generator must produce *valid* logs for the pack config (it
can use the pack's own `apply` to build state). The suite checks:

- determinism — replay twice → byte-identical state
- prefix property — `replay(prefix)` equals `apply_batch(prefix)` for every k
- void equivalence — a log with a `void` appended replays identically to
  the log with the target event removed
- integrity — replay of a prefix continued by `apply` equals full replay
- duplicate ids are rejected with `E_DUPLICATE_ID`

## Toy pack

`toy::ToyPack` is a deliberately football-shaped sport (periods + game
clock) used by the suite and by `sample_log(seed)`. It exists to prove the
engine abstraction before cricket assumptions land.