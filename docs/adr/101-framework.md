# ADR-101: Server framework

- Status: Accepted
- Date: 2026-12-05

## Context

Server needs REST + JSON, SSE/WebSocket realtime, and per-match processes. Candidate frameworks within the BEAM: Phoenix, Plug-only, or another stack entirely.

## Decision

Elixir/Phoenix. No requirement that public API endpoints use LiveView.

## Consequences

- Mature realtime (PubSub, channels, SSE) and OTP supervision for MatchServers.
- REST/JSON + OpenAPI stays the public contract (spec §9).