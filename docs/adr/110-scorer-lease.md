# ADR-110: Scorer lease and offline events

- Status: Proposed
- Date: 2026-12-05

## Context

Spec §8 allows a single active scorer per match (lease with heartbeat) and
offline-first scoring. A scorer can go offline past lease expiry; someone may
take over meanwhile. Server order wins; rejected events must never be dropped.

## Decision

- `scorer_leases` holds the current lease per match: holder, `epoch`, expiry.
  TTL 60 s, heartbeat every 20 s (WebSocket or `POST /matches/:id/lease`).
- `epoch` increases only when a *different* holder gets the lease (explicit
  takeover, or acquire after expiry). The same holder renewing or re-acquiring
  keeps its epoch.
- Every batch carries `Acta-Lease-Epoch`. A batch is ingested only if the caller
  is the current holder and the epoch matches. Expiry alone does not reject the
  holder's batches (it auto-renews), so offline queues survive if nobody took over.
- Otherwise the whole batch is rejected (`E_LEASE_REQUIRED` or
  `E_LEASE_REVOKED`), HTTP 409, and every event is stored in
  `ingest_rejections` for the scorer and organizer to review.
- Takeover needs organizer rights or a scorer grant plus a reason; it is written
  to `lease_history` (append-only), not to the event log.

## Consequences

- No engine change: lease events are not match facts, and `void` stays the only
  reserved core type.
- Events recorded offline by a displaced scorer need manual resolution (v1).
  Co-scoring stays out of scope (spec §15 Q4).
