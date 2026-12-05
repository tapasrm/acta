# ADR-109: Ingest transaction, dedupe key and single-writer guard

- Status: Accepted
- Date: 2026-12-05
- Amends: ADR-102

## Context

The engine (ADR-007) detects duplicates and id conflicts per match and mutates
its in-memory state on ingest. ADR-102's global `UNIQUE(event_id)` lets a client
resend another match's id: the engine accepts it, the insert fails, and the
MatchServer would diverge from Postgres. Rolling deploys can briefly run two
MatchServers for one match.

## Decision

- Events are keyed `PRIMARY KEY (match_id, seq)`, `UNIQUE (match_id, id)`, with
  `FOREIGN KEY (match_id, supersedes) REFERENCES events (match_id, id)`.
  Idempotency is per match; the index is a backstop, the engine is the mechanism.
- One batch = one transaction: `ingest_batches` row, accepted `events`,
  `ingest_rejections`, `match_views` upsert, one `outbox` row. Broadcast only
  after commit.
- A statement-level trigger locks the `matches` row, requires inserted seqs to
  be exactly `last_seq+1 ..`, and advances `matches.last_seq` (only the trigger
  may change it). A second writer fails with `23505` or `AC001`.
- Any database error after the engine accepted events: reply 503, crash the
  MatchServer, rebuild from the log on restart. Clients retry the same batch;
  idempotency makes the retry safe.

## Consequences

- Postgres alone guarantees an unforked, contiguous log even if two writers race.
- The in-memory runtime never needs rollback support.
- Measured (PG 16, local): ~5 ms for a 20-event batch with views and outbox;
  ~19 µs/event for bulk inserts (20k events in 0.39 s).
