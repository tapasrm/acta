# ADR-005: Numeric policy in state

- Status: Accepted
- Date: 2026-12-05

## Context

Determinism (spec §10) forbids replay divergence. Floats vary across platforms/precision and break byte-for-byte replay.

## Decision

Integers only in state; statistics views may use fixed-point (scaled integers).

## Consequences

- Run rates etc. are stored as integer pairs (scaled by a documented constant), formatted at the view layer.
- No f64 anywhere in pack state; enforced by review and property tests.