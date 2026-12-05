# ADR-111: Live delta protocol and resume

- Status: Accepted
- Date: 2026-12-05

## Context

Spec §9: live payloads are deltas plus periodic snapshots, with SSE
`Last-Event-ID` resume. The engine has no view diff, and corrections rewrite
past views.

## Decision

- SSE `id` is the match `seq`. Message types:
  - `snapshot`: `{seq, views}`, the full pack views (the same body as
    `GET /matches/:id`);
  - `delta`: `{from_seq, to_seq, events, live}`, the accepted canonical events
    plus the pack's small `live` view, for plain appends only;
  - heartbeat comment every 15 s.
- A batch containing a correction is published as a `snapshot`, never a delta,
  so clients don't need to undo anything.
- Connect: snapshot first. Resume with `Last-Event-ID`: deltas from the relay's
  per-match ring buffer (last 1000 seqs) if covered, else a snapshot. A relay
  that sees `from_seq != last + 1` reloads `match_views` and emits a snapshot.
- The competition stream carries `{match_id, seq, live}` per update.
- Relays (Publishing nodes) subscribe to PubSub; the MatchServer never serves
  viewers.

## Consequences

- Viewers need no engine or WASM; they render `views` and patch `live`.
- Requires the standard `live` view key from every pack (engine prerequisite E3).
- At-most-once PubSub is fine: seq gaps self-heal through snapshots.
