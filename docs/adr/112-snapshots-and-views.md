# ADR-112: Snapshots and match views

- Status: Accepted
- Date: 2026-12-05

## Context

plan-server v0.1 proposed engine-state snapshots every N events for MatchServer
restart. `MatchRuntime::from_log` needs the full log (dedupe map, corrections
refold from init), and replaying 10k toy events takes about 25 ms.

## Decision

- No engine-state snapshots in v0.1. MatchServer start = load the log (about
  2 ms for 10k rows) + `from_log`.
- `match_views (match_id, seq, views)` is upserted in the ingest transaction and
  is the public snapshot: `GET /matches/:id` with `ETag: "<seq>"`,
  `Cache-Control: public, max-age=2, stale-while-revalidate=10, stale-if-error=86400`.
- Revisit engine snapshots when p95 replay exceeds 100 ms (roughly 40k+ events
  or heavy packs). That needs an engine API to serialize `MatchRuntime`.

## Consequences

- The snapshot endpoint is consistent with the log by construction and works
  without a CDN (self-host).
- Reads survive a MatchServer or node outage (spec §10) through the database and
  CDN caching.
