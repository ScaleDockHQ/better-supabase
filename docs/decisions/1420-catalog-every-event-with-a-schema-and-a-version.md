# 1420: Catalog every event with a schema and a version

- Status: accepted
- Date: 2026-12-15
- Summary: Event schemas are generated from the blocks' TypeScript event maps, and each outbox row carries its version and cause

## Context

The blocks record 1,148 event types. Their data was typed in TypeScript only, so
a receiver outside the app had no schema, an AsyncAPI document listed the events
the app wrote down by hand, and nothing noticed a payload that changed. An
outbox row also did not say which event caused it, so a chain of automations
could not be followed.

## Decision

**Schemas come from the event maps.** `scripts/gen-event-catalog.ts` reads each
block's `EventMap` with the TypeScript compiler and writes
`src/event-catalog/catalog.generated.ts` and `schemas/events-v1.json` (JSON Schema
2020-12, one `$defs` entry per type and version). It fails when a schema changes
in a way a receiver would notice and the event keeps its version:
`event<T>({ version: 2 })` raises it, and the published document keeps the old
one. A new key keeps the version. `pnpm regen event-catalog` runs it.

**One module holds them.** `better-supabase/event-catalog` is the only entry that
imports the generated file. `eventCatalog(blockConfig, ...appEvents)` returns the
events of one config under the names that config gives its records. No block and
no runtime entry imports it.

**The envelope.** `outbox_events` gains `schema_version`, `causation_id` and
`correlation_id`, all nullable. The relay sends the last two as the CloudEvents
extensions `causationid` and `correlationid`, next to `traceparent` and
`partitionkey`, and `createOutbox({ dataschema: eventDataschema() })` names the
schema. A row from before the upgrade relays as version 1 and as the start of its
own chain.

**The cause travels with the client.** `$with({ cause })` and `withCause()` set
two transaction settings over Postgres and two request headers over the Data API.
`emit_event` reads the headers for the service role only, because a signed-in
client could otherwise attach its event to another chain.

**The cause stays inside.** The ids name events a reader may not be allowed to
see. Only the service role reads `outbox_events`, and `webhooks.sink()` publishes
the event without them, so a delivery's read permission (ADR 1412) still covers
all that a receiver gets.

**AsyncAPI needs no input.** `cloudEvents.catalog` adds every event to the
document, and `better-supabase spec emit asyncapi` renders it from the config when
the project has no API entry.

## Alternatives considered

- Writing the schemas by hand, or in Zod. 1,148 of them would drift from the
  types the blocks already use.
- Deriving them from the SQL payloads. The SQL names the keys but not their
  types. A test already compares its keys with the TypeScript maps.
- The schemas in each block's manifest. Every app would load them at run time.
- A `partitionkey` per record. It keeps the order per record, but a broker would
  no longer keep one organization's events in order, and a receiver that relies
  on today's key would break. It stays the organization.
- `correlation_id` filled in on the first event of a chain. It would be the row's
  own id, so the column stays null and the client fills it in.

## Consequences

Changing a payload is now a visible decision. The generated file is 326 KB of
source, so it must stay out of the runtime entries, which the bundle baseline
checks. There is no index on `correlation_id`: a query for one chain scans the
kept events. Event sourcing a process by its chain would need one.
