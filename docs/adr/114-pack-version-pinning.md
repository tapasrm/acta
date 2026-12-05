# ADR-114: Pack version pinning per match

- Status: Accepted
- Date: 2026-12-05

## Context

Replay must reproduce identical state forever (spec §10). Pack code will change
between deploys; a changed rule could alter the state of finished matches or
make stored logs invalid.

## Decision

- `matches` stores `pack_id`, `pack_version`, `pack_config`. These are frozen once
  the first event exists (enforced by trigger, `AC004`).
- The server binary ships every pack version still referenced by a match (the
  engine registry is keyed by id and version). A MatchServer refuses to start
  if its version is missing.
- Moving a match to a new pack version is an explicit admin migration: replay the
  log under the new version, compare views, then record the change in
  `audit_log`. Never implicit on deploy.

## Consequences

- Requires `PackDescription.version` and a versioned registry (engine
  prerequisite E4).
- Old pack versions are retired only after a migration job moves their matches.
