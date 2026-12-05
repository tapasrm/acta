# Plan: Server

Status: v0.2. Replaces v0.1 after the engine runtime rework (ADR-007).

Scope: ingest, persistence, real-time distribution, API and operations.
Stack: Elixir/Phoenix, Postgres 16+, `Phoenix.PubSub`, CDN in front of public
reads. See `spec.md` §5 and §8–11, `plan-engine.md`, and the schema in
`docs/db/schema.sql`.

## 1. Decisions

| ADR | Decision | Status |
|---|---|---|
| 101 | Phoenix; no LiveView requirement for the public API | Accepted |
| 102 | Postgres append-only event store | Accepted, amended by 109 |
| 103 | One GenServer per live match (MatchServer), `Registry` + `DynamicSupervisor` | Accepted |
| 104 | PubSub in-cluster, SSE for viewers, WebSocket for scorers, CDN snapshots | Accepted |
| 105 | Rustler NIF (dirty schedulers); WASM fallback | Accepted |
| 106 | Outbox → async projection workers; read models in Postgres | Accepted |
| 107 | Session/JWT for users; scoped tokens for devices and embeds | Accepted |
| 109 | One transaction per batch; `UNIQUE(match_id, id)`; DB-enforced contiguous seq and single writer | Proposed |
| 110 | Scorer lease with epoch; stale-epoch batches rejected and stored | Proposed |
| 111 | SSE `id` = seq; `snapshot` / `delta` messages; corrections publish snapshots | Proposed |
| 112 | No engine-state snapshots in v0.1; `match_views` is the public snapshot | Proposed |
| 113 | Every rejected event stored in `ingest_rejections` | Proposed |
| 114 | `pack_id` / `pack_version` / `pack_config` pinned per match | Proposed |

The Proposed ADRs must be accepted (or changed) before Phase 1 starts (step S0.6).

## 2. Architecture

```
Scorer app ──HTTPS/WS──► API (auth, lease, rate limit)
                           │
                           ▼
                 MatchServer (1 per active match, holds engine MatchRuntime via NIF)
                           │ 1. engine ingest  2. one DB transaction  3. reply  4. broadcast
                           ▼
   Postgres: ingest_batches, events, ingest_rejections, match_views, outbox
        │                         │                                │
        │ (after commit)          │ outbox (ordered, at-least-once)│ match_views
        ▼                         ▼                                ▼
   PubSub "match:<id>"     Projection workers               GET /matches/:id
        │                  (results, standings, stats)      (ETag = seq) ──► CDN
        ▼
   Publishing relays (SSE ring buffer, resume) ──► viewers / widgets / overlays
```

Principles:

- The MatchServer only writes. Viewers are served by relays, the snapshot
  endpoint and the CDN.
- Postgres is the source of truth. If memory and database could disagree, the
  MatchServer crashes and rebuilds from the log.
- The server is sport-agnostic. Anything sport-specific comes from pack views
  (`live`, `lifecycle`, `result`) and pack config.

## 3. Ingest path (ADR-109, ADR-110, ADR-113)

`POST /matches/:id/events:batch`, body `{"events": [...]}`, headers
`Authorization` (device token or session) and `Acta-Lease-Epoch`.

1. Plug pipeline: authenticate, check a `scorer` grant for the match or its
   competition (or organizer), rate limit, cap body size (1 MB, 2000 events).
2. Route to the MatchServer (start it on demand).
3. In the MatchServer:
   1. Lease check. The caller must be the current holder with a matching epoch.
      If the lease expired but nobody took over, auto-renew. Otherwise reject the
      whole batch (`E_LEASE_REQUIRED` / `E_LEASE_REVOKED`): store the rejections,
      reply 409.
   2. Stamp `received_at` (UTC, microseconds) on each event.
   3. Engine: `MatchRuntime.apply_batch` gives one outcome per event.
   4. One transaction:
      - insert the `ingest_batches` row;
      - insert accepted canonical events (a single multi-row insert);
      - insert `ingest_rejections`;
      - upsert `match_views` with the new views;
      - update `matches.status`, `started_at` and `ended_at` from the `lifecycle` view;
      - insert one `outbox` row.
   5. Commit fails: reply 503 and crash. The restart replays from Postgres, and
      the client retries the same batch (idempotent).
   6. Commit succeeds: reply 200 with `[{status, seq | error}]`, then broadcast a
      `delta` (plain appends) or `snapshot` (batch had a correction) on
      `match:<id>`, plus a summary on `competition:<id>`.
4. Duplicates are answered from the engine, with no database write except the
   batch row.

HTTP results: 200 with per-event outcomes (even if some are rejected), 400 for a
malformed body, 401/403 for auth, 409 for the lease, 413 for size, 429 for rate
limit, 503 for persistence failure (retry with the same body).

## 4. MatchServer lifecycle

- `Matches.ensure_started(match_id)` goes through `Registry` and a
  `DynamicSupervisor` (Horde in Phase 6).
- `init/1`:
  - load the match row; refuse to start if its pinned pack version isn't
    available (ADR-114);
  - stream the events ordered by seq;
  - call `from_log` on a dirty scheduler;
  - load the lease.
- Hibernate after 10 minutes without a batch; stop after 60 minutes. Corrections
  after `match_end` simply start it again.
- Memory: the runtime holds the full log (about 5 MB per 10k-event match). The
  idle stop keeps this bounded. Measure it in S6.3.

## 5. Live protocol (ADR-111)

- `GET /matches/:id/stream` (SSE):
  - first message: `snapshot {seq, views}`;
  - then `delta {from_seq, to_seq, events, live}` for plain appends, or
    `snapshot` after a correction;
  - a heartbeat comment every 15 s.
- Resume with `Last-Event-ID`. The relay replays from a per-match ring buffer
  (last 1000 seqs) or sends a snapshot. A seq gap seen by a relay triggers a
  reload of `match_views`.
- `GET /competitions/:id/stream`: `{match_id, seq, live}` per update.
- `GET /matches/:id` returns `match_views.views` with `ETag: "<seq>"` and
  `Cache-Control: public, max-age=2, stale-while-revalidate=10, stale-if-error=86400`.

## 6. Phoenix contexts

| Context | Responsibility |
|---|---|
| `Accounts` | Users, identities, sessions, API tokens, role grants, authorization policy |
| `Directory` | Players (privacy), teams, memberships, venues. Renamed from `Registry` to avoid clashing with Elixir's `Registry` |
| `Competitions` | Competitions, stages, entries, fixtures, generation, standings rules |
| `Matches` | Match lifecycle, MatchServer supervision, scorer lease |
| `Ingest` | Batch pipeline (§3), rejections, idempotency |
| `Engine` | NIF wrapper, versioned pack registry, `from_log`/`apply_batch`/`views` |
| `Projections` | Outbox consumers: match results, standings, player stats |
| `Publishing` | SSE relays, snapshot endpoint, widgets, overlays, static export |
| `Admin` | Moderation, rejection review, lease takeover, audit views |

## 7. Data model

The reference DDL is `docs/db/schema.sql`. Tests: `docs/db/test_schema.sql`
(35 checks) and `docs/db/test_concurrency.sh` (racing writers). The invariants
table is in `docs/db/README.md`. Highlights:

- `events`: `PRIMARY KEY (match_id, seq)`, `UNIQUE (match_id, id)`,
  self-FK on `(match_id, supersedes)`, append-only triggers plus `REVOKE`.
  A statement-level trigger keeps seq contiguous and enforces a single writer
  through `matches.last_seq`.
- `matches` pins the pack once scoring starts; tenancy is enforced with
  composite FKs.
- `ingest_batches` links every event to the token, user and lease epoch that
  sent it (audit, spec §11).
- `players` carries privacy (`is_minor`, `visibility`). Payloads hold ids only,
  so anonymizing a player never touches the log.
- Partition `events` by `hash(match_id)` once it passes about 100M rows. The keys
  already lead with `match_id`.

## 8. Engine prerequisites (tracked in plan-engine)

| ID | Item | Needed by |
|---|---|---|
| E1 | Rustler NIF crate. `MatchRuntime` as a resource (`new`, `from_log`, `apply_batch`, `views`, `log_since`); `from_log` on a dirty CPU scheduler; panics caught and returned as error tuples | S1.4 |
| E2 | Parity fixtures: NIF output byte-identical to Rust (canonical JSON) | S1.4 |
| E3 | Standard view keys, checked by conformance: `live` (small), `lifecycle` (not_started / live / completed), `result` (`outcome`, `winner_team_id`, integer `team_stats`) | S1.6, S2.2, S4.4 |
| E4 | `PackDescription.version` and a registry keyed by `(id, version)` | S1.1 |
| E5 | Pack-declared standings inputs and points rules (spec §6.2) | S4.4 |
| E6 | Cricket pack (engine Phase 2) | S1.8 |

## 9. Phases and steps

### Phase 0: Skeleton (1 week)

- S0.1 Phoenix app under `server/`, `mix format`/credo/dialyzer, ExUnit with the
  Ecto SQL sandbox.
- S0.2 `docker compose up` brings up the app plus Postgres 16, with seeds and a
  health endpoint `GET /healthz` (DB check).
- S0.3 CI: server job (format, credo, dialyzer, test) and a `db-schema` job that
  runs `docs/db` tests against a Postgres service.
- S0.4 OpenAPI: `open_api_spex` scaffolding, spec served at `/openapi.json`, SDK
  generation smoke test.
- S0.5 Telemetry: Phoenix/Ecto/VM metrics, structured JSON logs, request ids.
- S0.6 Accept or amend ADR-109 to ADR-114.
- Exit: compose up gives a green health check; CI is green; ADRs are decided.

### Phase 1: Accounts, ingest and MatchServer (3–4 weeks). Milestone M2, part 1

- S1.1 Ecto migrations reproducing `docs/db/schema.sql`. CI diffs
  `pg_dump --schema-only` against it.
- S1.2 `Accounts`:
  - email/password sessions (phx.gen.auth) and an OAuth provider;
  - device and embed tokens (hashed, scoped, revocable);
  - a `role_grants` policy module with an `authorize(actor, action, resource)` plug.
- S1.3 Organizations, teams, matches: CRUD for organizers (enough to create a
  match with a pinned pack).
- S1.4 `Engine`: wrap the NIF (E1/E2), versioned pack registry with toy first.
  Property test: Elixir `apply_batch` matches the Rust golden outputs.
- S1.5 MatchServer per §4, with lease state loaded at start.
- S1.6 Ingest pipeline per §3, including rejection storage and status from
  `lifecycle`.
- S1.7 Lease endpoints: `POST /matches/:id/lease` (acquire, renew, release,
  takeover with a reason) and `lease_history`.
- S1.8 Cricket pack wired in (E6).
- Exit tests:
  - kill the MatchServer mid-match: the rebuilt state and views are byte-identical;
  - resending a batch gives all `duplicate`;
  - an id from another match is accepted as new and never crashes;
  - two MatchServers for one match: the second fails with `AC001`/`23505`, and the
    log is unforked;
  - stale epoch gives 409, with the events stored;
  - p95 ingest < 100 ms on the 20-event benchmark.

### Phase 2: Real-time publishing (2 weeks). Milestone M2, part 2

- S2.1 PubSub topics `match:<id>` and `competition:<id>`; publish after commit.
- S2.2 Publishing relay processes: ring buffer per match, gap detection,
  snapshot reload.
- S2.3 SSE endpoints per §5 with `Last-Event-ID` resume and heartbeats.
- S2.4 `GET /matches/:id` snapshot with ETag/304 and cache headers; works with no
  CDN.
- S2.5 Rate limiting on public endpoints (per IP and per token), with connection
  caps per node.
- S2.6 Minimal viewer page (static HTML + EventSource), rendering `views`.
- Exit: on one node, 10k SSE viewers with p95 score-to-viewer < 2 s. In front of
  a CDN, a 100k-viewer snapshot polling test (spec §10).

### Phase 3: Scorer sessions and offline sync (2 weeks). Milestone M3

- S3.1 WebSocket `scorer:<match_id>` channel: batch ingest, acks with seq,
  rejection feed, lease heartbeat and status, takeover notice.
- S3.2 `GET /matches/:id/rejections` plus resolve actions (resubmitted,
  discarded, superseded).
- S3.3 Offline harness (ExUnit property tests). Drop, reorder, duplicate and delay
  batches; expire and take over leases; crash the MatchServer and the node.
- Exit: randomized chaos runs converge to one canonical log equal to the engine
  replay; every rejection is visible to the scorer.

### Phase 4: Competitions and standings (3 weeks). Milestone M5

- S4.1 Competitions, stages, entries and fixtures CRUD; organizer console API.
- S4.2 Fixture generation (round robin, single knockout) with manual edits and
  knockout progression through `home_from_fixture_id`.
- S4.3 Projection runner: one ordered consumer per projection over `outbox` with
  `projection_cursors`; idempotent on `(match_id, seq)`.
- S4.4 `match_results` from the `result` view (E3); standings from results with
  ordered tiebreakers (E5). Corrections recompute the affected stage.
- S4.5 Public competition pages and feeds, plus a static HTML/JSON export job.
- Exit: a mini tournament runs through the API with the correct table, including
  after a corrected result and a void.

### Phase 5: Football and multi-sport (2 weeks). Milestone M4

- S5.1 Football pack wired in. Late-entry events are allowed by the API; display
  order is `(period, seconds, seq)` from views.
- S5.2 Grep audit for sport-specific code in `server/`; any fix goes into the
  engine or an ADR.
- Exit: both sports run concurrently under load with no cricket regressions.

### Phase 6: Scale, security, ops (ongoing). Milestone M6

- S6.1 Embeds and widgets (`GET /embed/:token`) and overlay URLs for streaming
  tools.
- S6.2 `libcluster` plus a Horde registry (one MatchServer per match
  cluster-wide); relay tier or CDN polling for very large audiences.
- S6.3 Capacity: replay memory per match, live matches per node, ingest
  throughput. Record in `docs/capacity.md`.
- S6.4 Security:
  - role-enforcement test matrix (every write × every role);
  - abuse controls on public submission;
  - token rotation;
  - audit views.
- S6.5 Observability: OpenTelemetry traces across API → MatchServer → DB →
  relay; Prometheus metrics; SLO alerts.
- S6.6 Backups (PITR), restore drills, migration and pack-upgrade runbooks
  (ADR-114), and partitioning `events`.
- Exit: documented capacity numbers, runbooks, a passed restore drill.

## 10. API surface (v1)

```
POST   /auth/session, /auth/oauth/:provider      users
POST   /tokens            DELETE /tokens/:id     device/embed tokens (organizer)
POST   /organizations/:org/{teams,players,venues,competitions,matches}   CRUD (organizer)
GET    /competitions/:id, /competitions/:id/standings, /competitions/:id/fixtures
GET    /competitions/:id/stream                  SSE (public)
GET    /matches/:id                              snapshot (ETag, cacheable)
GET    /matches/:id/stream                       SSE (public)
GET    /matches/:id/events?after_seq=            canonical log page (scorer/organizer)
POST   /matches/:id/events:batch                 scorer with lease
POST   /matches/:id/lease                        acquire|renew|release|takeover
GET    /matches/:id/rejections                   scorer/organizer
POST   /matches/:id/rejections/:rid/resolve      scorer/organizer
GET    /players/:id, /teams/:id                  privacy applied
GET    /embed/:token                             widget data
GET    /openapi.json
```

Error bodies are `{code, message, field?}`. The engine codes (`E_*`), lease codes
and HTTP mapping are documented in the OpenAPI spec, from which client SDKs are
generated.

## 11. Testing

| Layer | What |
|---|---|
| DB | `docs/db/test_schema.sql`, `test_concurrency.sh` (CI `db-schema` job) |
| Unit | Contexts, policy module, lease state machine |
| Engine boundary | Golden fixtures through the NIF, byte-identical to Rust |
| Property | Ingest pipeline vs engine replay; projection idempotency |
| Chaos | Offline sync harness (S3.3); MatchServer/node kills |
| Load | Golden-match simulator at 1x/10x; SSE spike profile (steady, then 20x in seconds); reconnect storm |
| Failure | Kill node, partition DB, slow consumer, CDN down |

Targets come from spec §10; results go in `docs/capacity.md`.

## 12. Risks

| Risk | Mitigation |
|---|---|
| NIF crash takes down the VM | Catch panics in the NIF, dirty schedulers, fuzzed engine, WASM fallback (ADR-105) |
| Memory diverges from DB | Crash-and-rebuild on any persistence error; DB trigger guarantees an unforked log (ADR-109) |
| Two writers during deploy or partition | `matches.last_seq` row lock + PK; Horde in Phase 6 |
| Displaced offline scorer loses work | Rejections stored and shown; takeover is explicit and audited (ADR-110) |
| Reconnect storms | Jittered client backoff, snapshot endpoint behind CDN, per-node connection caps |
| Hot match overloads one node | MatchServer only writes; relays and CDN serve viewers |
| Pack upgrade changes old matches | Pinned versions; explicit migration job (ADR-114) |
| Runtime memory per live match | Idle hibernate/stop; engine snapshots if needed (ADR-112) |
| Ops burden for self-hosters | Single node, compose, no Postgres extensions, sane defaults |

## 13. Definition of done (v0.1)

- Cricket end to end: offline scorer to live viewer, tolerant of crashes,
  reconnects and lease takeover.
- Documented API (OpenAPI), compose deployment, load-test report against spec §10.
- Football and competitions land in v0.2 per the `spec.md` milestones.

## 14. Open questions

1. Lease TTL and heartbeat (60 s / 20 s) for poor rural connectivity. Validate
   with field tests.
2. Whether organizers may edit the log on behalf of a scorer (corrections as an
   organizer) without taking the lease.
3. Retention for resolved rejections (180 days proposed) and for `audit_log`.
4. Hosted multi-tenant vs single-tenant self-host defaults (signup, org creation).
