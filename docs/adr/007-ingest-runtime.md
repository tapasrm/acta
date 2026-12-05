# ADR-007: Ingest runtime, outcomes and canonical JSON

- Status: Accepted
- Date: 2026-12-05
- Amends: ADR-002, ADR-108

## Context

The P1 runtime (`replay`/`apply_batch` over a slice, with a pre-scan for
`supersedes`) did not meet spec §6.1/§8:

- `apply_batch` started from `init` each call, so duplicates and voids could
  only see the current batch, never the stored log.
- Exclusions were collected before validation, so a *rejected* correction
  still removed its target (silent data loss).
- Voids could target later, unknown or void events and were accepted as
  no-ops; replay did not check `seq`, `match_id` or envelope shape.
- Outcomes were binary; "duplicate" was an error code.
- Determinism was compared on in-memory values, and "canonical key order"
  (ADR-002) was not defined for JSON-value state.

## Decision

1. `acta_core::runtime::MatchRuntime` owns one match's canonical log and
   folded state. `ingest(event) -> Outcome` / `apply_batch(events)` validate
   against the *current canonical state* (§8 step 3).
2. `Outcome` is `accepted{seq} | duplicate{seq} | rejected{error}`,
   serialized with a `status` tag. `seq` is assigned on acceptance
   (contiguous from 1); any client-sent `seq` is ignored. Rejections never
   consume a `seq`.
3. Every incoming event is parsed as the strict envelope (UUIDs, RFC3339,
   no unknown fields, object payload, non-zero `seq`/`period`/
   `schema_version`), must match the runtime's `match_id`, and is stored and
   passed to the pack in canonical form (`serde` re-serialization; UUIDs
   lowercased, `null` optionals omitted, timestamps kept verbatim).
4. Idempotency: an already-accepted `id` is `duplicate` if the content
   matches ignoring `seq` and `received_at`, else `E_ID_CONFLICT`. A rejected
   `id` is not recorded and may be retried.
5. Corrections (amends ADR-108). `supersedes` must name an earlier accepted
   event that is not a void and not already corrected (`E_CORRECTION_TARGET`,
   `E_ALREADY_CORRECTED`); a void must carry `supersedes`; an event cannot
   supersede itself. A correction is accepted only if the log refolded without
   the target (plus the superseding event at its own position, for non-voids)
   still validates; otherwise it is rejected (the pack's error if the
   superseding event is itself invalid, else `E_CORRECTION_CONFLICT`). A
   rejected correction excludes nothing.
6. `replay` / `MatchRuntime::from_log` apply the same rules to a stored log
   and additionally require `seq == position + 1` (`E_SEQ`) and unique ids
   (`E_DUPLICATE_ID`).
7. Canonical JSON (amends ADR-002): `acta_core::canonical::to_canonical_string`
   sorts keys lexicographically at every level and emits no whitespace,
   independent of `serde_json`'s map implementation. Determinism (§10) is
   defined on these bytes. `find_float` enforces ADR-005 in the conformance
   suite.

## Consequences

- Server ingest maps `Outcome` 1:1 to the §8 per-event result; a match
  process holds a `MatchRuntime` (or rebuilds one with `from_log`).
- Corrections cost one refold (`O(n)`); plain events are `O(1)` folds.
  Measured on the toy pack (release): about 4 µs/event ingest, 25 ms to replay
  10k events, 5 ms per void refold.
- A correction that would orphan later events (e.g. voiding `match_start`)
  is refused, so the canonical log always replays.
- A superseding event applies at its own log position, not the target's.
  Revisit if in-place semantics are needed for cricket ball corrections.
- Conformance v1 checks ingest/replay agreement on every prefix, byte-level
  determinism, the float ban, idempotency, and void/supersede equivalence
  against a seq-preserving reference fold, so packs may record `seq`.
