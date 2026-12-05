# ADR-006: Schema versioning

- Status: Accepted
- Date: 2026-12-05

## Context

Event logs are permanent; payload schemas will evolve. Old logs must keep replaying (plan-engine Phase 5).

## Decision

Every event carries `schema_version` (envelope-level, from the pack). Packs provide upcasters that translate old events to the current schema before replay.

## Consequences

- Replay always runs against the latest schema; version 1 is the baseline.
- Pack authors must write upcasters when changing payload shape; migration tests are part of the conformance suite.