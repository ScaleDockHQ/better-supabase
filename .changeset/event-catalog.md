---
"better-supabase": minor
---

Every event a block records has a JSON Schema and a version. `eventCatalog(blockConfig, ...appEvents)` from the new `better-supabase/event-catalog` lists the events of your config, `cloudEvents: { source, catalog }` adds them to an AsyncAPI document, and `better-supabase spec emit asyncapi` writes that document from the config when the project has no API entry. `createOutbox({ dataschema: eventDataschema() })` names the published schema of each relayed event. `event()` takes a Standard Schema and a `version`, so your own events are listed the same way.

**Breaking:** `better-supabase gen` no longer writes `blockEventSchemas` and `appTableEventSchemas`. Run `gen` and use the catalog instead:

| Old                                                    | New                                                  |
| ------------------------------------------------------ | ---------------------------------------------------- |
| `blocks: { ...blockEventSchemas }` in `cloudEvents`    | `catalog: eventCatalog(blockConfig)`                 |
| `blocks: { ...appTableEventSchemas }` in `cloudEvents` | `catalog: eventCatalog(blockConfig, appTableEvents)` |
