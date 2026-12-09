---
"better-supabase": minor
---

`better-supabase gen api` writes a REST API for block entities with no hand-written route: Next.js route handlers (list with `q`, `sort`, `limit`, `after` and filters, get, create, update and delete), an OpenAPI 3.1 document with RFC 9457 Problem Details errors, and MCP tool definitions for `createMcp`. List the entities in `gen.entityApi`; each must declare the new `api` field in its block manifest, which `contracts.contract` and `incidents.incident` do. The routes and tools call the block client as the caller and are the app's code: a `// @bsb-hash` line lets `gen api` rewrite a file until you edit it, and formatting does not count as an edit. `entityWireSchema(schema)` from `better-supabase/blocks` validates the JSON form of a block input, turning ISO strings into Temporal values and integer strings into `bigint`s. `ENTITY_API_OPERATIONS`, `ENTITY_API_PLACEHOLDERS`, `EntityApi`, `EntityApiOperation` and `EntityWireSchema` are new exports.
