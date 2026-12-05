# Plan: Server

Scope: ingest, persistence, real-time distribution, API, and operations. Stack: Elixir/Phoenix, Postgres, a message bus for projections, CDN in front of public reads. See `spec.md` §8-10.

## 1. Decisions to lock first (ADRs)

| ADR | Decision | Default |
|---|---|---|
| 101 | Framework | Phoenix (no LiveView requirement for public API) |
| 102 | Event store | Postgres append-only table, `UNIQUE(match_id, seq)` and `UNIQUE(event_id)` |
| 103 | Per-match concurrency | One GenServer per live match, registered via `Registry`, supervised |
| 104 | Fan-out | `Phoenix.PubSub` in-cluster; CDN for public snapshots; SSE for viewers |
| 105 | Rules integration | Rustler NIF (dirty schedulers); WASM fallback |
| 106 | Projections | Async workers from outbox; read models in Postgres, analytics later in ClickHouse |
| 107 | Auth | Session/JWT for users, scoped tokens for devices and embeds |

## 2. Architecture

```
Scorer app ──HTTPS/WS──► API ──► MatchServer (1 per live match)
                                   │ validate+apply via engine
                                   ▼
                          Postgres (events, outbox)
                                   │
              ┌────────────────────┼─────────────────────┐
              ▼                    ▼                     ▼
        PubSub (deltas)     Projection workers     Snapshot publisher
              │                    │                     │
        SSE/WS viewers      Read models/stats       CDN (cached JSON)
```

**MatchServer** (the core idea): holds canonical state in memory, serializes writes per match (single writer, no locks), persists, then broadcasts. On crash or restart it rebuilds state by replaying the log (optionally from a snapshot) and resumes.

## 3. Phoenix contexts

| Context | Responsibility |
|---|---|
| `Accounts` | Users, tokens, roles |
| `Registry` | Players, teams, memberships, venues |
| `Competitions` | Competitions, stages, fixtures, standings |
| `Matches` | Match lifecycle, scorer lease, MatchServer supervision |
| `Ingest` | Batch validation, idempotency, seq assignment |
| `Engine` | NIF/WASM wrapper, pack registry |
| `Projections` | Scorecards, stats, standings builders |
| `Publishing` | SSE/WS, snapshots, widgets, exports |
| `Admin` | Moderation, audit views |

## 4. Data model (initial tables)

```
events(id uuid pk, match_id, seq bigint, type, payload jsonb, clock jsonb,
       scorer_id, supersedes, schema_version, recorded_at, received_at)
       UNIQUE(match_id, seq)
snapshots(match_id, up_to_seq, state jsonb, created_at)
outbox(id, match_id, seq, published_at null)
matches, fixtures, stages, competitions, teams, players, memberships,
standings, users, api_tokens, audit_log
```

Rules: events partitioned by time or hash of `match_id` once volume warrants; never UPDATE/DELETE events; snapshots every N events (e.g. 200).

## 5. Phases

### Phase 0: Skeleton (1 week)
- Phoenix app, Postgres, docker compose, CI, OpenAPI scaffolding, telemetry setup.
- Exit: health endpoint, migrations, lint/test pipeline.

### Phase 1: Ingest and MatchServer (2-3 weeks)
- Events table, batch endpoint `POST /matches/:id/events:batch`.
- MatchServer with replay-on-start, idempotent writes, per-event result codes.
- Scorer lease with heartbeat and takeover rules.
- Engine integration with a toy pack, then cricket.
- Exit: crash a MatchServer mid-match; state recovers identically; duplicate batch is a no-op.

### Phase 2: Real-time publishing (2 weeks)
- PubSub topics per match and per competition.
- SSE endpoint with `Last-Event-ID` resume; snapshot-then-delta handshake.
- Public cached snapshot endpoint (ETag, short TTL) so most viewers never hit the live path.
- Minimal viewer page.
- Exit: 10k simulated viewers on one node, p95 delta delivery < 1 s.

### Phase 3: Scorer sessions and offline sync (2 weeks)
- WebSocket channel for scorer (acks, lease status, rejected-event feedback).
- Client sync contract tests with an offline simulation harness (drop, reorder, duplicate, delay).
- Exit: randomized sync chaos tests converge to the same canonical log.

### Phase 4: Competitions and standings (3 weeks)
- CRUD, fixture generation (round robin, knockout), result propagation.
- Standings projection with ordered tiebreaker rules.
- Public competition pages and feeds.
- Exit: full mini tournament run via API with correct table.

### Phase 5: Football and multi-sport hardening (2 weeks)
- Football pack wired in; late-entry handling in API validation.
- Server changes must stay sport-agnostic; fix engine/server boundary if not.
- Exit: both sports run concurrently under test load.

### Phase 6: Scale, security, ops (ongoing)
- Cluster with `libcluster`, node-aware match registry (Horde or consistent hashing) so a match lives on one node.
- Fan-out tier: edge relay nodes or CDN-backed polling for very large audiences.
- Rate limits, abuse controls, role enforcement tests, audit log.
- Observability: Telemetry, OpenTelemetry traces, Prometheus metrics, structured logs.
- Backups and restore drills; migration runbook.
- Exit: documented capacity numbers and runbooks.

## 6. API surface (v1 outline)

```
POST   /auth/...                        sessions, tokens
GET    /competitions, /competitions/:id, /competitions/:id/standings
GET    /matches/:id                     snapshot (cacheable)
GET    /matches/:id/stream              SSE (public)
POST   /matches/:id/events:batch        scorer only
POST   /matches/:id/lease               acquire/renew scorer lease
GET    /players/:id, /teams/:id         registry
GET    /embed/:token                    widget data
```
OpenAPI is the contract; client SDKs are generated from it.

## 7. Load and reliability testing

- Simulator that replays golden matches at real and accelerated speed.
- Viewer load generator (SSE) with spike profile: steady, then 20x in seconds ("big moment" test).
- Failure tests: kill node, partition DB, slow consumer, thundering herd on reconnect.
- Targets from `spec.md` §10; record results in `docs/capacity.md`.

## 8. Risks

| Risk | Mitigation |
|---|---|
| NIF crash takes down the VM | Dirty schedulers, fuzzed engine, WASM sandbox fallback option |
| Reconnect storms after outage | Jittered client backoff, snapshot endpoint behind CDN, per-node connection limits |
| Hot match overloads one node | Match process only does writes; viewers served from CDN/relay tier |
| Scorer lease conflicts | Explicit takeover with audit event; clear UX for rejected events |
| Ops burden for self-hosters | Single-node default, sane defaults, one-command compose, upgrade docs |

## 9. Definition of done (v0.1)

- Cricket end-to-end: offline scorer to live viewer, tolerant of crash and reconnect.
- Documented API, compose deployment, load-test report.
- Football and competitions land in v0.2 per milestones in `spec.md`.
