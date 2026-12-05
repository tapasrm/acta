# ADR-113: Storage of rejected events

- Status: Proposed
- Date: 2026-12-05

## Context

Spec §8: rejected events never silently dropped. Clients may lose their local
queue; organizers need to review events orphaned by a lease takeover; abuse
controls need evidence.

## Decision

- Every rejected event is stored in `ingest_rejections` with its raw JSON, batch
  position, code, message and field, in the ingest transaction.
- Rows are immutable except the resolution columns (`resolved_at`,
  `resolved_by`, `resolution` = resubmitted | discarded | superseded).
- Duplicates are not stored (counted on `ingest_batches` and in metrics).
- Retention: unresolved rows are kept; resolved rows are pruned after 180 days
  by an admin job running as the table owner.

## Consequences

- `GET /matches/:id/rejections` (scorer/organizer) can surface everything the
  server refused.
- Storage grows with abusive traffic, so rate limits apply before ingest.
