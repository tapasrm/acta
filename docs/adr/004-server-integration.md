# ADR-004: Server integration for the engine

- Status: Accepted
- Date: 2026-12-05

## Context

The Elixir server needs the Rust engine on its hot path (validate/apply per event). Options: Rustler NIF (in-VM), WASM sandbox (Wasmtime), or an out-of-process service.

## Decision

Rustler NIF for the hot path, with a WASM sandbox as a fallback option.

## Consequences

- NIF speed; a panic in the NIF can take down the BEAM VM — mitigated by dirty schedulers and fuzzed engine (plan-server risk table).
- Fallback path exists but is not built in v0.1; revisit if NIF stability disappoints (spec §15 Q2).