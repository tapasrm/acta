# ADR-103: Per-match concurrency model

- Status: Accepted
- Date: 2026-12-05

## Context

Events for one match must serialize (validate against current canonical state, assign contiguous seq). A single writer per match avoids locks and races.

## Decision

One GenServer per live match ("MatchServer"), registered via `Registry`, supervised. It validates+applies, persists, then broadcasts. On crash/restart it rebuilds state by replaying the log (optionally from a snapshot).

## Consequences

- Single writer per match; throughput per match bounded, fine at eventing rates.
- Cross-node distribution (Horde/consistent hashing) deferred to server Phase 6.