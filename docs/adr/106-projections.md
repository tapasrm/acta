# ADR-106: Projections

- Status: Accepted
- Date: 2026-12-05

## Context

Scorecards, standings and stats are derived views (spec §2), must not block the ingest path, and must survive worker crashes without loss.

## Decision

Async projection workers consume from an outbox table in Postgres; read models stored in Postgres. Analytics beyond relational reads (ClickHouse) deferred.

## Consequences

- At-least-once delivery to workers; projections must be idempotent on (match_id, seq).
- No message broker dependency in v0.1; outbox table suffices.