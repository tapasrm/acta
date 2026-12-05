# acta-core

Shared, deterministic core for the open sports scoring platform: event
envelope (spec §6.1), error taxonomy, pack model and replay runtime.

## Modules

- `envelope` — strict event envelope (unknown fields rejected; non-zero
  `seq`/`clock.period`/`schema_version`; object payload)
- `time` — RFC3339 parser; timestamps re-serialize byte-for-byte
- `error` — `RuleError` / `EngineError`; core codes in `error::codes`
- `pack` — `Pack` trait (init/validate/apply/views, pure over JSON),
  `PackHandle`, and the pack registry (`describe`/`register`/`registry_handle`)
- `runtime` — `MatchRuntime` (`ingest`/`apply_batch` → `Outcome`
  accepted/duplicate/rejected, seq assignment, validated void/supersede) and
  strict `replay`/`from_log` (ADR-007)
- `canonical` — canonical JSON bytes and float detection (ADR-002/005)
- `schema` — envelope JSON Schema (`envelope_schema()`)

## Ingest

```rust
let mut rt = MatchRuntime::new(pack.clone(), match_id, config.clone())?;
for outcome in rt.apply_batch(&incoming) {
    // Accepted { seq } | Duplicate { seq } | Rejected { error }
}
let stored: &[Value] = rt.log(); // canonical events, seq = index + 1
assert_eq!(&replay(&pack, &config, stored)?, rt.state());
```

## Rules

- Packs are pure functions: no I/O, clocks, randomness or global state.
- `apply` is only ever called after `validate` passed.
- Replay is deterministic: same log + config → identical canonical JSON
  bytes (`canonical::to_canonical_string`), equal to the ingested state.
- `void` is a reserved event type; packs never see it.

## Commands

```sh
cargo test --workspace             # all tests
cargo run --example dump_schema     # print the envelope JSON Schema
cargo fmt && cargo clippy --all-targets -- -D warnings
```

The conformance suite and clocked toy pack live in `../testkit`; bindings
(WASM/FFI/NIF) arrive in Phase 3.