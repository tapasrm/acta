# ADR-108: Void and supersede handling in the replay runtime

- Status: Accepted; amended by [ADR-007](007-ingest-runtime.md)
- Date: 2026-12-05

## Context

The event log is append-only (spec §4.1): corrections are new events, never
edits. `supersedes` (envelope, spec §6.1) and `void` must behave identically
for every pack, so handling cannot be delegated to packs.

## Decision

Void/supersede is generic in `acta_core::runtime`:

- An event is excluded from replay when its `id` appears in any other
  event's `supersedes` field.
- A `type: "void"` event is consumed by the core (never validated/applied
  by the pack) and excludes its target.
- A non-void event carrying `supersedes` replaces its target: the target
  is excluded, the superseding event applies.
- Voids target backwards in log order; targets are matched by id across
  the whole log, so the runtime pre-scans before folding.
- A repeated `id` is rejected with `E_DUPLICATE_ID`; voided/superseded
  events are skipped with `Ok` (accepted, no state change) in
  `apply_batch`.
- Voids are not voidable (no void-of-void); this keeps replay a single
  deterministic pass.

## Consequences

- Packs never see void events; their `validate`/`apply` only handle their
  own event types plus the generic envelope.
- Replay remains `O(n)` with a pre-scan plus one fold.
- Server ingest (plan-server Phase 1) maps `apply_batch` results to
  accepted/duplicate/rejected acks; a rejected event is never applied and
  must not be silently dropped (spec §8).