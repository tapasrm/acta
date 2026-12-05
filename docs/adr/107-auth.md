# ADR-107: Auth

- Status: Accepted
- Date: 2026-12-05

## Context

Users (email/OAuth) and devices/embeds need different credential types (spec §11); scorer rights are scoped per match or competition.

## Decision

Session or JWT for user auth; scoped API tokens for devices and embeds. Authorization checked per match/competition role on every write.

## Consequences

- Scorer lease endpoints authenticate with scoped tokens, not user sessions.
- Role model (owner/organizer/scorer/team_manager/viewer) enforced server-side per write (spec §5).