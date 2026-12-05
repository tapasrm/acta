# ADR-001: Implementation language for the rules engine

- Status: Accepted
- Date: 2026-12-05

## Context

The engine must run identically on device (mobile), in browsers, and on the server (spec §2: same rules logic everywhere). Candidates: Rust, a declarative DSL, TypeScript, or embedding an existing interpreter.

## Decision

Implement the engine in Rust.

## Consequences

- One implementation compiled to native (server), WASM (web), and FFI (mobile via UniFFI) — no divergent rules.
- Contributor barrier for Rust-shy pack authors; mitigated later by declarative config for simple sports (spec §15 Q1).
- Unsafe code is forbidden in engine crates (workspace lint).