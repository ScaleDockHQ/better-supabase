---
"better-supabase": minor
---

An outbox event records the event that caused it and the chain both belong to. `$with({ tenant, cause })` and `withCause(transport, cause)` pass the cause on, automations do it for every action, and the relay sends `causationid` and `correlationid` as CloudEvents extensions. The outbox also stores the version of each event's schema. Events stored before the upgrade are relayed as version 1 and as the start of their own chain.

**Breaking.** Run `better-supabase upgrade` for `outbox`, which adds the columns `schema_version`, `causation_id` and `correlation_id` and three arguments to `emit_event`. Deploy the migration before the code. An `OutboxEvent` you build yourself, such as in a test, needs `schemaVersion` and `correlationId`, and a `BlockEvent` needs `id`. Pass the cause on in your automations, or their events start a new chain:

| Old                                            | New                                                          |
| ---------------------------------------------- | ------------------------------------------------------------ |
| `clients: (tenant) => admin.$with({ tenant })` | `clients: (tenant, cause) => admin.$with({ tenant, cause })` |
