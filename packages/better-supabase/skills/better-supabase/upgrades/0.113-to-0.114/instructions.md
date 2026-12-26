---
from: "0.113"
to: "0.114"
breaking:
  document-links: "`document-links` records every conversion, and a live copy blocks a cancel."
  event-catalog: "`gen` no longer writes `blockEventSchemas` and `appTableEventSchemas`."
  outbox-causation: "Outbox events carry a schema version, a cause and a correlation id."
  state-machine-events: "A state machine names its events after its record."
codemods: []
---

# 0.113 to 0.114

## document-links

Run `better-supabase upgrade` for `document-links`; it copies the links the
older columns and relations hold. Then check:

| Old                                                   | New                                                                               |
| ----------------------------------------------------- | --------------------------------------------------------------------------------- |
| Cancelling an order or a quote with a live copy works | fails with `DOCUMENT_LINKS_LIVE`; `on: { quote: { cancel: false } }` turns it off |
| One open quantity per line                            | one per target type; `lines({ type, id, targetType })` reads one                  |
| `document_links.read` reads every link                | the caller also needs the read permission of both document types                  |
| `900_better_supabase_209_payments.sql`                | `900_better_supabase_193_payments.sql`, renamed by the upgrade                    |

A conversion now needs the block: `better-supabase add document-links`.

## event-catalog

Run `better-supabase gen`, then in `cloudEvents` replace
`blocks: { ...blockEventSchemas }` with `catalog: eventCatalog(blockConfig)`,
and pass `appTableEvents` as the second argument where you spread
`appTableEventSchemas`.

## outbox-causation

Run `better-supabase upgrade` for `outbox` and deploy the migration before the
code. An `OutboxEvent` your code or a test builds needs `schemaVersion` and
`correlationId`, and a `BlockEvent` needs `id`. In automations, change
`clients: (tenant) => admin.$with({ tenant })` to
`clients: (tenant, cause) => admin.$with({ tenant, cause })`, or their events
start a new chain.

## state-machine-events

`better-supabase upgrade` renames them in stored automations, webhook endpoints
and outbox consumers. In code, `status.changed`, `status.paused`,
`status.resumed` and `status.flagged` become `<record>.status_changed` and so
on, such as `deal.status_changed`; `*.status_changed` covers every machine.
Save stored workflow definitions with a `status.changed` trigger again under
the new name. The event types come from the generated `machineEvents`, passed
as a further argument of `defineBlocks`.
