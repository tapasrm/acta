# acta-core

Shared, deterministic core for the open sports scoring platform: event
envelope (spec §6.1), error taxonomy, pack model and replay runtime.

## Modules

- `envelope` — event envelope types; `recorded_at`/`received_at` are
  validated RFC3339 `Timestamp`s
- `time` — RFC3339 parser/serializer (no chrono; leap seconds rejected)
- `error` — `RuleError` / `EngineError` taxonomy with stable codes
- `pack` — `Pack` trait (init/validate/apply/views, pure over JSON),
  `PackHandle`, and the pack registry (`describe`/`register`/`registry_handle`)
- `runtime` — `replay` and `apply_batch`; generic void/supersede handling;
  `E_DUPLICATE_ID` idempotency check
- `schema` — envelope JSON Schema (`envelope_schema()`)

## Rules

- Packs are pure functions: no I/O, clocks, randomness or global state.
- `apply` is only ever called after `validate` passed.
- Replay is deterministic: same log + config → identical state JSON.

## Commands

```sh
cargo test --workspace             # all tests
cargo run --example dump_schema     # print the envelope JSON Schema
cargo fmt && cargo clippy --all-targets -- -D warnings
```

The conformance suite and clocked toy pack live in `../testkit`; bindings
(WASM/FFI/NIF) arrive in Phase 3.