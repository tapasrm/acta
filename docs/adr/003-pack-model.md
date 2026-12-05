# ADR-003: Pack model

- Status: Accepted
- Date: 2026-12-05

## Context

Sport rules are pluggable (spec §4: sport packs, conformance suite). A declarative DSL could cover simple sports but will strain cricket/football semantics.

## Decision

Packs are compiled Rust crates implementing the core Pack interface. A declarative configuration layer for simple sports may be added later, on top of the same interface.

## Consequences

- Full expressiveness for cricket/football rules from day one.
- Adding a pack requires compiling; the conformance suite is the quality gate (spec §4.5).
- A DSL remains an open question (spec §15 Q1), not a v1 deliverable.