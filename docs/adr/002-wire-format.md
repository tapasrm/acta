# ADR-002: Wire format for events and state

- Status: Accepted; amended by [ADR-007](007-ingest-runtime.md)
- Date: 2026-12-05

## Context

Events are persisted forever (append-only log) and must replay byte-for-byte deterministically (spec §10). The wire format must be stable, human-readable, and portable across every runtime.

## Decision

JSON via serde, with canonical key ordering (serde derive order, stable across builds). No floats on the wire for state values.

## Consequences

- Deterministic replay requires stable serialization: field order comes from the struct declaration, not map iteration.
- Slightly larger payloads than a binary format; acceptable for v1.
- Golden tests can diff JSON strings directly.