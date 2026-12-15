# 1333: gen api writes editable routes from entity declarations

- Status: accepted
- Date: 2026-12-09
- Summary: `gen api` writes REST routes, an OpenAPI document and MCP tools from the `api` declaration of block entities, as code the app can edit

## Context

Apps on better-supabase wrote one route per block method by hand to put a
block entity behind REST, and a consuming app tracked the routes it still
lacked with a coverage script. `createResources` and `createMcp` serve the app's own
tables, and `createOpenApi` describes block instances only as `POST
/<instance>/<verb>` calls, because block methods take different arguments
(`create({ organizationId, input })`, `update({ contractId, changes })`) and
nothing declared how to call them. A request body also carries dates and money
as JSON strings, while a block's input schemas check Temporal values and
`bigint`s.

## Decision

An entity declares `api` in its block manifest (`EntitySurface.api`): one call
template per REST operation (`list`, `get`, `create`, `update`, `delete`),
written after `db.<instance>.` with the placeholders `$id`, `$body`, `$query`
and `$tenant`. `pnpm catalog` copies the templates to the preset catalog with
the export name of each input schema. `contracts.contract` and
`incidents.incident` declare it first.

`better-supabase gen api` reads `gen.entityApi`, resolves each entity against
the catalog and runs its emitters (`EntityApiEmitter`, `apiVersion: 1`):
Next.js route handlers on `bsb.route`, the list query module, an OpenAPI 3.1
document with RFC 9457 Problem Details responses (validated against the
official schema before anything is written) and MCP tool definitions. Bodies
go through `entityWireSchema(schema)` from `better-supabase/blocks`, which
turns ISO strings into Temporal values and integer strings into `bigint`s
before the block's schema runs. The routes and tools call the block client as
the caller, so authorization stays in RLS and the block.

The routes and tools are the app's code. They carry a `// @bsb-hash` line
over their code with whitespace, commas, semicolons, quotes, parentheses and
comment stars removed, and the new `editable` file policy rewrites a file only
while the hash matches. An edited file is kept with no conflict; formatting is
not an edit. The list queries and the document are always rewritten.

## Alternatives considered

- A runtime router over block entities, like `createResources`: no code to
  edit, so an app that needs one more check per route forks the whole router.
  The generated code is short and can be changed in place.
- Structured call descriptions (`{ method, tenant: "organizationId", body:
  "input" }`): block signatures vary too much (`changes: [...]`, nested
  ids), so the description grows into a small language. A template is the
  code itself.
- Writing the routes once with the `create` policy: an app could never pick
  up a fix to a file it never touched.

## Consequences

Each entity that should get routes declares `api`; most entities still have
none (BS-F11). Delete routes and domain actions (`transition`, `close`) wait
for entities that declare them with a body schema. Only Next.js has an
emitter; Hono is the next one and reads the same resolved entities.
