# ADR-105: Rules integration on the server

- Status: Accepted
- Date: 2026-12-05

## Context

Same decision surface as ADR-004, from the server's perspective.

## Decision

Rustler NIF for validate/apply on the hot path, using dirty schedulers; WASM (Wasmtime) sandbox as fallback if NIF proves unsafe.

## Consequences

- NIF panics are a VM-crash risk; mitigated by fuzzed engine and dirty scheduler use.
- Fallback is a design option, not a built deliverable in v0.1.