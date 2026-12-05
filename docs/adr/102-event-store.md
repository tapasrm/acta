# ADR-102: Event store

- Status: Accepted; amended by [ADR-109](109-ingest-transaction.md) (dedupe key is per match)
- Date: 2026-12-05

## Context

Events are the single source of truth (spec §2), append-only (spec §4.1), with server-assigned contiguous `seq` per match (spec §6.1) and client-generated `id` for idempotency.

## Decision

Postgres append-only `events` table with `UNIQUE(match_id, seq)` and `UNIQUE(event_id)`. No UPDATE/DELETE ever; corrections are new events (`supersedes`).

## Consequences

- Idempotent batch ingest enforced by the unique index on `event_id`.
- Partitioning by time or hash of `match_id` deferred until volume warrants (plan-server §4).