# ADR-104: Real-time fan-out

- Status: Accepted
- Date: 2026-12-05

## Context

Viewer fan-out targets 100k+ concurrent (spec §10); the match process must not be on the viewer path (plan-server risk table).

## Decision

`Phoenix.PubSub` in-cluster for deltas; SSE for viewers with `Last-Event-ID` resume; WebSocket channel for scorer sessions; public snapshots cached at CDN with ETags.

## Consequences

- Viewers served from cache/relay tier; MatchServer only does writes.
- Reconnect storms mitigated by jittered backoff (server Phase 6).