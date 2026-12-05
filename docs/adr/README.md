# ADRs

| ADR | Title | Status |
|---|---|---|
| [001](001-implementation-language.md) | Implementation language for the rules engine | Accepted |
| [002](002-wire-format.md) | Wire format for events and state | Accepted, amended by 007 |
| [003](003-pack-model.md) | Pack model | Accepted |
| [004](004-server-integration.md) | Server integration for the engine | Accepted |
| [005](005-numeric-policy.md) | Numeric policy in state | Accepted |
| [006](006-schema-versioning.md) | Schema versioning | Accepted |
| [007](007-ingest-runtime.md) | Ingest runtime, outcomes and canonical JSON | Accepted |
| [101](101-framework.md) | Server framework | Accepted |
| [102](102-event-store.md) | Event store | Accepted, amended by 109 |
| [103](103-match-server.md) | Per-match concurrency model | Accepted |
| [104](104-fanout.md) | Real-time fan-out | Accepted |
| [105](105-rules-integration.md) | Rules integration on the server | Accepted |
| [106](106-projections.md) | Projections | Accepted |
| [107](107-auth.md) | Auth | Accepted |
| [108](108-void-supersede-runtime.md) | Void/supersede in replay runtime | Accepted, amended by 007 |
| [109](109-ingest-transaction.md) | Ingest transaction, dedupe key, single-writer guard | Proposed |
| [110](110-scorer-lease.md) | Scorer lease and offline events | Proposed |
| [111](111-live-protocol.md) | Live delta protocol and resume | Proposed |
| [112](112-snapshots-and-views.md) | Snapshots and match views | Proposed |
| [113](113-rejection-storage.md) | Storage of rejected events | Proposed |
| [114](114-pack-version-pinning.md) | Pack version pinning per match | Proposed |

New ADRs: copy `0000-template.md`, number sequentially (engine 0xx, server 1xx), add a row here.