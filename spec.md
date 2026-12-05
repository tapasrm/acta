# Spec: Open Sports Scoring & Publishing Platform (working title)

Status: Draft v0.1 · Initial sports: Cricket, Football (soccer)

## 1. Purpose

An open source platform for scoring live matches, running tournaments, and publishing results in real time, for grassroots through semi-pro sport. Scorers work offline-first on a phone; viewers follow live on web and mobile.

## 2. Goals

- Sport-agnostic core with sport rules provided as pluggable **sport packs**.
- Append-only **event log** is the single source of truth; all scorecards and stats are derived.
- **Offline-first** scoring with safe, idempotent sync.
- Real-time publishing to viewers at large fan-out, with cheap caching for read-heavy traffic.
- Same rules logic runs on device and server (no divergent implementations).
- Self-hostable with `docker compose`; operable by a small team.

## 3. Non-goals (v1)

- Video streaming/transcoding (provide score overlay URLs only).
- Payments, subscriptions, betting or prediction markets.
- Automated highlights/AI features.
- Copying any third-party product's code, design or branding.

## 4. Principles

1. Events are facts; corrections are new events. Never edit history.
2. Rules are pure functions: `(state, event) -> state`.
3. Generic code must not assume sport semantics (runs, goals, overs, clocks).
4. A second, structurally different sport is the test of the abstraction.
5. Every sport pack must pass a shared conformance suite.

## 5. Domain model

```
Organization
  └─ Competition (league / tournament / series)
       ├─ Stage (group, round robin, knockout)
       └─ Fixture ──► Match ──► Event log
Team ─< Membership >─ Player        (registry shared across sports)
Match ─ participants: Team A, Team B, officials, scorers
```

Key entities: `Organization, User, Player, Team, Membership, Competition, Stage, Fixture, Match, Event, Standing, Venue`.

Roles: `owner, organizer, scorer, team_manager, viewer`. Scorer rights are scoped per match or competition.

## 6. Event model

### 6.1 Envelope

```json
{
  "id": "uuid (client-generated, idempotency key)",
  "match_id": "uuid",
  "seq": 123,
  "type": "delivery",
  "payload": {},
  "clock": { "period": 1, "seconds": 2052 },
  "recorded_at": "RFC3339 (device time)",
  "received_at": "RFC3339 (server time)",
  "scorer_id": "uuid",
  "supersedes": "event uuid | null",
  "schema_version": 1
}
```

- `seq` is assigned by the server, contiguous per match; it defines canonical order.
- `id` makes retries idempotent: re-sending the same `id` is a no-op.
- `clock` is optional (required by sports with a game clock, ignored by others).
- `supersedes` / `void` events express corrections. The log is never mutated.
- Payload schemas are defined and versioned by each sport pack.

### 6.2 Sport pack interface

```
init(config)            -> state
validate(state, event)  -> ok | error{code, message}
apply(state, event)     -> state
views(state)            -> { scorecard, summary, live, ... }
```

Packs also declare: event type schemas, config schema, supported formats, and standings rules. Functions must be pure, deterministic and side-effect free.

### 6.3 Cricket pack (v1 events)

`match_start, toss, innings_start, delivery, batter_change, bowler_change, retire, interruption, penalty_runs, innings_end, result_override, match_end`

`delivery` payload covers: batter, non-striker, bowler, runs off bat, extras (wide, no-ball, bye, leg-bye) with runs, wicket (kind, player out, fielder), shot region, ball-type tags. Config: format, overs per innings, powerplays, ball type (leather/tennis), max overs per bowler, free hit rule, DLS/par handling (v1: manual target).

Derived views: scorecard, over-by-over, partnerships, wagon wheel data, run rate / worm / Manhattan series, bowler figures.

### 6.4 Football pack (v1 events)

`match_start, lineup_submitted, kickoff, goal, own_goal, card, substitution, period_end, extra_time_start, var_review, penalty_shootout_kick, match_end, injury_time_announced`

Events carry `clock`. Late entry is allowed: events may be recorded after the fact with an explicit match minute. State is therefore ordered by `(period, seconds, seq)` for display, but by `seq` for audit.

Config: periods and length, extra time, shootout, squad size, substitution limits.

Derived views: scoreline, timeline, lineups, cards, scorers, minutes played.

## 7. Competition and standings

- Stage types: round robin, groups, knockout, league + playoffs.
- Standings are projections computed from match results via a pluggable rules list.
- Tiebreakers are an ordered list per competition (e.g. points, head-to-head, goal difference, net run rate).
- Fixture generation: v1 round robin and single knockout, manual edit supported.

## 8. Offline sync protocol

1. Client appends events locally with client UUIDs and a local sequence hint.
2. On connectivity, client posts a batch to `POST /matches/:id/events:batch`.
3. Server validates each event against current canonical state using the pack, assigns `seq`, persists, and returns per-event result (accepted / duplicate / rejected with reason).
4. Client reconciles: accepted events get canonical `seq`; rejected events surface to the scorer.
5. Single active scorer per match by default (lease with heartbeat); optional co-scorer mode is out of scope for v1.

Conflict policy: server order wins; rejected events never silently dropped.

## 9. Publishing and API

- REST + JSON for CRUD and queries; OpenAPI spec is the contract.
- Live: Server-Sent Events per match and per competition (`Last-Event-ID` for resume); WebSocket channel for scorer sessions.
- Live payloads are deltas plus periodic snapshots.
- Public read endpoints are cacheable (CDN-friendly ETags).
- Embeddable widgets (scoreboard, standings) and overlay URLs for streaming tools.
- Static HTML/JSON export for a competition.

## 10. Non-functional requirements

| Area | Target (initial, revisit after load tests) |
|---|---|
| Score-to-viewer latency | p95 < 2 s |
| Concurrent live viewers per match | 100k+ with CDN + fan-out tier |
| Event ingest | < 100 ms p95 per accepted event |
| Availability | Scoring continues offline; reads survive server outage via cache |
| Determinism | Replay of any log reproduces identical state byte-for-byte |
| Self-host | Single `docker compose up` with Postgres |

## 11. Security and privacy

- Auth: email/OAuth for users; scoped API tokens for devices and embeds.
- Authorization checked per match/competition role on every write.
- Audit trail comes from the event log (who, when, supersedes).
- Minor-player privacy controls (hide profile, initials only) from v1 data model.
- Rate limiting on public endpoints; abuse controls on public score submission.

## 12. Architecture summary

- `engine/`: Rust core (envelope, replay, pack runtime, conformance harness), bindings to WASM, mobile (UniFFI), Elixir (Rustler or port).
- `packs/`: `cricket`, `football`.
- `server/`: Elixir/Phoenix (ingest, match processes, realtime, API), Postgres, message bus for projections.
- `web/`: public site and organizer console.
- `mobile/`: scorer and viewer apps.

See `plan-engine.md` and `plan-server.md`.

## 13. Licensing

Proposal: engine, packs, SDKs and API specs under Apache-2.0; server and apps under AGPL-3.0. Decision pending (see open questions).

## 14. Milestones

| M | Outcome |
|---|---|
| M0 | Repo, CI, envelope schema, ADRs |
| M1 | Engine + cricket pack passing golden tests |
| M2 | Server ingest + live SSE + minimal viewer page |
| M3 | Offline scorer app (cricket) end to end |
| M4 | Football pack and scorer UI; abstraction fixes |
| M5 | Competitions, standings, fixtures |
| M6 | Player registry, stats, embeds, public beta |

## 15. Open questions

1. Rust engine vs. a declarative DSL for simple sports: where is the cut-off?
2. WASM on server (via Wasmtime) vs. native NIF for Elixir: safety vs. speed.
3. Mobile stack: native Kotlin/Swift vs. Flutter/React Native with the shared engine.
4. Co-scoring and multi-device conflict handling after v1.
5. Player identity across competitions and sports; merge and dedupe rules.
6. Final license model and trademark policy.
7. Project name.
