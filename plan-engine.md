# Plan: Rules Engine

Scope: the shared, deterministic core that validates events, applies them to state, and derives views. Runs on device, in browsers, and on the server. See `spec.md` §6.

## 1. Decisions to lock first (ADRs)

| ADR | Decision | Default |
|---|---|---|
| 001 | Implementation language | Rust |
| 002 | Wire format for events/state | JSON (serde), with canonical key ordering |
| 003 | Pack model | Compiled Rust packs; declarative config for simple sports later |
| 004 | Server integration | Rustler NIF for hot path, WASM sandbox as fallback |
| 005 | Numeric policy | Integers only in state (no floats); stats views may use fixed-point |
| 006 | Schema versioning | `schema_version` per pack; upcasters for old events |

## 2. Workspace layout

```
engine/
  crates/
    core/         envelope, ids, errors, Pack trait, replay runtime
    schema/       JSON Schema generation, validation
    testkit/      conformance suite, golden runner, property helpers
    wasm/         wasm-bindgen wrapper
    ffi/          UniFFI bindings (Kotlin/Swift)
    nif/          Rustler bindings for Elixir
  packs/
    cricket/
    football/
  fixtures/       golden logs + expected views
```

## 3. Core API (Rust sketch)

```rust
pub trait Pack {
    type Config; type State; type Event;
    fn init(cfg: &Self::Config) -> Self::State;
    fn validate(s: &Self::State, e: &Self::Event) -> Result<(), RuleError>;
    fn apply(s: &Self::State, e: &Self::Event) -> Self::State;   // pure
    fn views(s: &Self::State) -> Views;
}
```

Runtime functions exposed to all bindings (type-erased over JSON):
`init(pack, config)`, `apply_batch(pack, state, events) -> {state, results}`, `replay(pack, config, events)`, `views(pack, state)`, `describe(pack)` (schemas, versions).

Rules: no I/O, no clocks, no randomness, no global state. `apply` assumes `validate` passed.

## 4. Phases

### Phase 0: Foundations (1 week)
- Cargo workspace, CI (fmt, clippy, tests), cargo-deny, MSRV policy.
- Envelope types, error taxonomy (`RuleError{code,message,field}`), stable error codes.
- Exit: envelope round-trips JSON; schema generated and published.

### Phase 1: Runtime and testkit (1-2 weeks)
- `Pack` trait, type-erased registry, replay and batch apply.
- Void/supersede handling in core (generic, not per pack).
- Idempotency: duplicate `id` detection helper.
- Conformance suite v0: determinism (replay twice == equal), prefix property (state after n events equals replay of first n), void then replay equals filtered replay.
- Exit: toy pack passes conformance.

### Phase 2: Cricket pack (3-4 weeks)
- State: innings, over/ball counters, strike rotation, batter/bowler records, extras, partnerships, fall of wickets.
- Rules: legal vs illegal deliveries, free hit, end-of-over rotation, bowler over limits, powerplay tracking, all-out and target chase result, tie/no-result.
- Views: scorecard, over summary, run-rate series, wagon wheel and Manhattan data.
- Config variants: T20, ODI, custom overs, tennis-ball rules.
- Tests: golden logs from real and synthetic matches (hand-verified), property tests (runs conserve; balls per over; no negative states).
- Exit: 20+ golden matches pass; fuzzed logs never panic.

### Phase 3: Bindings (2 weeks, parallel with phase 2 tail)
- WASM package + TypeScript types (generated from schema).
- UniFFI for Kotlin/Swift; Rustler NIF with dirty scheduler for large replays.
- Cross-language parity test: same golden fixtures produce identical JSON in every binding.
- Exit: parity test green in CI for all targets.

### Phase 4: Football pack (3 weeks)
- State: periods, clock, score, lineups, subs (limits), cards (second yellow = red), shootout.
- Late-entry events and display ordering `(period, seconds, seq)`.
- Views: timeline, lineups, scorers, minutes played.
- Any engine change needed here must be generic; record each as an ADR.
- Exit: conformance suite + football goldens pass with no cricket regressions.

### Phase 5: Hardening (ongoing)
- Upcasters and schema migration tests (old logs still replay).
- Performance: replay 10k-event match < 50 ms; apply < 50 µs per event.
- `cargo fuzz` on event parsing and apply.
- Pack authoring guide and `cargo generate` template.
- Exit: v0.1.0 tagged, docs published.

## 5. Testing strategy

| Layer | Tooling |
|---|---|
| Unit | `cargo test` per rule |
| Golden | JSON log + expected views, reviewed by humans |
| Property | `proptest`: invariants per sport |
| Conformance | shared suite every pack must pass |
| Parity | same fixtures through WASM, FFI, NIF |
| Fuzz | `cargo fuzz` on untrusted event input |

## 6. Risks

| Risk | Mitigation |
|---|---|
| Abstraction fits cricket but not football | Build football skeleton early (phase 1 toy pack includes a clocked sport) |
| Rule ambiguity (cricket laws, local rules) | Config flags per rule, documented defaults, cite law/clause in comments |
| Binding drift | Single JSON contract + parity tests in CI |
| Schema churn | Version from day one; never remove fields without upcaster |
| Contributor barrier (Rust) | Declarative config for simple sports; clear authoring guide |

## 7. Definition of done (v0.1)

- Cricket and football packs, conformance and parity suites green.
- Published crates/packages, JSON Schemas, TypeScript types.
- Docs: architecture, pack authoring, event reference.
