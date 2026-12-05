# acta-core

Shared, deterministic core for the open sports scoring platform: event
envelope (spec §6.1), error taxonomy, pack registry, and the envelope JSON
Schema export.

## Layout

- `src/envelope.rs` — event envelope types, canonical JSON round-trip
- `src/error.rs` — `RuleError` / `EngineError` taxonomy with stable codes
- `src/pack.rs` — type-erased pack registry (`describe`, `register`)
- `src/schema.rs` — envelope JSON Schema (`envelope_schema()`)

## Commands

```sh
cargo test --workspace            # run all tests
cargo run --example dump_schema    # print the envelope JSON Schema
cargo fmt && cargo clippy --all-targets -- -D warnings
```

The `Pack` trait (init/validate/apply/views), replay runtime and conformance
suite land in Phase 1 — see `../../docs/adr/` and `../..plan-engine.md`.