# Acta — Open Sports Scoring & Publishing Platform

An open-source platform for scoring live matches, running tournaments, and
publishing results in real time — built for grassroots through semi-pro
sport. Scorers work offline-first on a phone; viewers follow live on web and
mobile.

Initial sports: **cricket** and **football (soccer)**, but the core is
sport-agnostic: rules come from pluggable **sport packs**, and the server
never assumes sport semantics.

See `spec.md` for the full product specification.

## Core ideas

- **Events are facts.** An append-only, per-match event log is the single
  source of truth; every scorecard, standings table and stat is derived from
  it. Corrections are new events (`void` / `supersedes`), never edits.
- **One rules engine everywhere.** The same deterministic Rust core validates
  and applies events on the scorer's device and on the server, so the two can
  never drift.
- **Rules are pure functions**: `(state, event) -> state`. No I/O, no clocks,
  no randomness — replaying the same log always produces byte-identical
  views, which makes offline sync and crash recovery safe.
- **The database enforces the invariants.** Contiguous per-match sequence
  numbers, append-only guards, idempotency keys and single-writer protection
  live in PostgreSQL triggers and constraints, not just in application code.
- **Offline-first scoring.** Batches are idempotent (client-generated event
  ids), a scorer lease decides who may write, and rejected events are stored
  and shown — never silently dropped.
- **Self-hostable.** Single node, `docker compose`, stock PostgreSQL 16+,
  no extensions, operable by a small team.

## Repository layout

```
engine/            Rust workspace: the deterministic rules core
  crates/core/       envelope, error taxonomy, pack trait, replay runtime
  crates/testkit/    shared conformance suite + a clocked toy pack
  packs/             sport packs (cricket, football — per plan-engine)
server/            Elixir/Phoenix API server (plan in plan-server.md)
  lib/acta/          contexts: Accounts, Matches, Ingest, Engine, ...
  priv/repo/migrations   Ecto migrations reproducing docs/db/schema.sql
docs/
  db/                reference PostgreSQL schema + behavioural tests
  adr/               architecture decision records (001-0xx engine, 1xx server)
spec.md            product specification
plan-engine.md     plan & phases for the rules engine
plan-server.md     plan & phases for the server
```

## Architecture

```
Scorer app ──HTTPS/WS──► API (auth, lease, rate limit)
                           │
                           ▼
                 MatchServer (1 GenServer per live match,
                             holds the engine runtime via a NIF)
                           │  1. engine ingest   2. one DB transaction
                           ▼                        3. reply   4. broadcast
   Postgres: events (append-only), match_views, outbox, ...
        │                          │
        ▼ (after commit)           ▼ (ordered, at-least-once)
   PubSub "match:<id>"       Projection workers (results, standings)
        │
        ▼
   SSE relays / snapshot endpoint (ETag) ──► viewers, widgets, CDN
```

Key decisions (see `docs/adr/`): Phoenix + Postgres event store (ADR-101/102),
one MatchServer per match (ADR-103), PubSub + SSE for viewers (ADR-104),
Rustler NIF engine integration (ADR-105), outbox-driven projections
(ADR-106), one transaction per ingest batch with DB-enforced contiguous seq
and single writer (ADR-109), scorer lease with epochs (ADR-110), stored
rejections (ADR-113), pack pinning per match (ADR-114).

## Getting started

### Server (Elixir 1.18, OTP 28, PostgreSQL 16+)

```sh
cd server
mix setup                 # deps + create/migrate + seeds (local Postgres)
mix phx.server            # API at http://localhost:4000
```

Useful endpoints: `GET /healthz` (DB check), `GET /openapi.json` (OpenAPI 3
spec; client SDKs generate from it).

Local database credentials come from `PGUSER`/`PGHOST`/`PGPASSWORD`
(defaults to the current user on localhost). Or run the whole stack with
Docker:

```sh
SECRET_KEY_BASE="$(cd server && mix phx.gen.secret)" docker compose up --build
```

Quality gates (also what CI runs):

```sh
mix precommit    # compile --warnings-as-errors, format, credo --strict,
                # dialyzer, test
```

### Engine (Rust, MSRV 1.75)

```sh
cd engine
cargo test --workspace
cargo clippy --all-targets -- -D warnings
```

### Database schema tests

`docs/db/schema.sql` is the reference DDL; Ecto migrations must reproduce it
exactly. CI verifies this by diffing `pg_dump --schema-only` of a
reference-loaded database against a migrated one:

```sh
sh server/verify_schema.sh   # behavioural checks + pg_dump diff
```

Standalone schema tests and a concurrent-writer race test:

```sh
createdb acta_schema
psql -d acta_schema -f docs/db/schema.sql
psql -d acta_schema -f docs/db/test_schema.sql      # 35 checks, rolled back
PSQL=psql docs/db/test_concurrency.sh              # racing writers
```

## Testing strategy

| Layer | What |
|---|---|
| DB | `docs/db/test_schema.sql` (invariants: append-only, contiguous seq, tenancy, privacy), `test_concurrency.sh` (unforked log under racing writers) |
| Engine | unit, golden-match fixtures, property tests, shared conformance suite |
| Server unit | contexts, policy, lease state machine (TDD, ExUnit + SQL sandbox) |
| Engine boundary | parity fixtures through the NIF, byte-identical to Rust output |
| Chaos | offline-sync harness: drop/reorder/duplicate batches, kill MatchServer/node |
| Load | golden-match simulator, SSE spike/reconnect-storm profiles; results in `docs/capacity.md` |

## Status

The project is in early v0.1 development:

- Engine: envelope, type-erased pack trait/registry, replay runtime with
  generic void/supersede and duplicate detection, conformance suite, RFC3339
  timestamps, canonical JSON (see `git log` and `plan-engine.md`).
- Server: Phase 0 skeleton done (healthz, OpenAPI, JSON logs, compose, CI),
  baseline migration reproducing the reference schema (S1.1). Accounts,
  ingest pipeline, MatchServer, live publishing and sport packs land per
  `plan-server.md` phases.
- ADRs 001–0xx and 101–114 are all accepted; new decisions go through
  `docs/adr/0000-template.md`.

## Contributing

- Decisions require an ADR (engine 0xx, server 1xx); update
  `docs/adr/README.md` with every new one.
- `docs/db/schema.sql` is authoritative: schema changes land in new
  migrations *and* in the reference DDL together — CI fails if they drift.
- Server changes go through `mix precommit`; engine changes through
  `cargo fmt`/`clippy`/`test`.
- The server must stay sport-agnostic: anything sport-specific belongs in a
  sport pack or an ADR, not in `server/lib/`.

## License

To be determined — see `spec.md` §3 for scope and non-goals.
