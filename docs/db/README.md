# Database

`schema.sql` is the reference PostgreSQL schema for the server (PostgreSQL 16+,
no extensions). Ecto migrations must reproduce it; CI diffs
`pg_dump --schema-only` of a migrated database against this file once the
server exists (plan-server S1.1).

## Running the tests

```sh
createdb acta_schema
psql -d acta_schema -v ON_ERROR_STOP=1 -f docs/db/schema.sql
psql -d acta_schema -v ON_ERROR_STOP=1 -f docs/db/test_schema.sql    # 35 checks, rolled back
PSQL="psql" docs/db/test_concurrency.sh                             # two racing writers
```

`test_concurrency.sh` creates and drops its own database.

## Tables

| Area | Tables |
|---|---|
| Tenancy and identity | `organizations`, `users`, `user_identities`, `user_tokens`, `organization_members` |
| Access | `api_tokens` (device, embed, service), `role_grants` (organizer, scorer, team_manager, viewer; org, competition, match or team scope) |
| Registry | `venues`, `teams`, `players` (privacy: `is_minor`, `visibility`), `memberships` |
| Competitions | `competitions`, `stages`, `stage_entries`, `fixtures` |
| Matches | `matches` (pinned pack, `last_seq`), `match_officials`, `scorer_leases`, `lease_history` |
| Event store | `ingest_batches`, `events`, `ingest_rejections` |
| Read models | `match_views`, `outbox`, `projection_cursors`, `match_results`, `standings` |
| Audit | `audit_log` |

## Invariants and where they are enforced

| Invariant | Engine | Database |
|---|---|---|
| Envelope shape, UUIDs, RFC3339 | `MatchRuntime` | column types; payload/clock are objects |
| Idempotency per match | `Duplicate` / `E_ID_CONFLICT` | `UNIQUE (match_id, id)` |
| Contiguous seq, single writer | assigns seq | statement trigger on `matches.last_seq` (`AC001`), PK (`23505`) |
| Corrections target an earlier event of the same match | `E_CORRECTION_TARGET` | FK `(match_id, supersedes)`; `void` needs `supersedes` |
| Log is append-only | n/a | triggers (`AC002`) + `REVOKE` on `acta_app` |
| Pack pinned once scoring starts | n/a | `matches_guard` (`AC004`) |
| `last_seq` written only by the event trigger | n/a | `matches_guard` (`AC003`) |
| Rejections never dropped | `Rejected` outcome | `ingest_rejections`; only resolution columns mutable; 180-day retention after resolution |
| Same-tenant references | n/a | composite FKs `(organization_id, id)` |
| Minor privacy | n/a | `players.visibility`; minors can't be public with a photo |

Custom SQLSTATEs: `AC001` seq/writer violation, `AC002` append-only violation,
`AC003` direct `last_seq` write, `AC004` pack change after first event.

## Format rules the server must follow

- `events.recorded_at` is the client's text, stored verbatim.
- `events.received_at` is stamped by the server and passed to the engine as
  `YYYY-MM-DDTHH:MM:SS.ffffffZ` (UTC, microseconds), so `timestamptz` round-trips
  it exactly and the rebuilt envelope is byte-identical.
- Event payloads reference players and teams by id only; names are resolved at
  publish time with `players.visibility` applied.

## Measured (PostgreSQL 16.2, local)

- 20-event batch + `match_views` upsert + `outbox`: about 5 ms.
- Bulk insert: about 19 µs/event (20k events in 0.39 s).
- Loading a 10k-event log for `from_log`: about 2 ms.
