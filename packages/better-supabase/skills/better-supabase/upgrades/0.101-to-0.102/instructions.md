---
from: "0.101"
to: "0.102"
breaking:
  ended-session-tokens: "A bearer token is refused once the process ended its session."
  approval-outcome-fields: "`ApprovalOutcome` carries `decidedBy` and `comment`."
  inventory-read-fields: "Inventory level and variant reads carry new fields."
  json-schema-draft-07: "Database JSON checks no longer check `format`, and forms declare draft-07."
  mcp-table-operations: "`createMcp` registers only list and get tools for a table."
  mcp-result-budget: "MCP tool results have a byte budget and are marked as untrusted."
  pg-net-http-post: "Every pg_net call goes through `better_supabase.http_post`."
  realtime-join-guard: "A private topic does not join when the token shows the key is missing."
  request-concurrency: "A connection sends at most 8 PostgREST requests at once."
codemods: []
---

# 0.101 to 0.102

## ended-session-tokens

Sign-out, a role change or an account deletion now ends the token at once, with
a 401, even with `verifyBearerSession` off. A client that kept using the token
until it expired has to refresh or sign in again.

## approval-outcome-fields

Add both fields where your code or a test builds an `ApprovalOutcome` from
`better-supabase/workflow-sdk`.

## inventory-read-fields

Add these where your code or a test builds the objects itself:

- `StockLevelRead` and `InventoryLowStock`: `reorderQuantity`, `maxLevel`,
  `supplierType`, `supplierId`, `suggestedQuantity`.
- `StockVariantRead`: `onHand`, `allocated`, `available`, `incoming`.

A levels table of your own keeps its shape when you map `max_level`,
`reorder_supplier_type` and `reorder_supplier_id` to `null`.

## json-schema-draft-07

pg_jsonschema does not check `format` reliably, so the generated checks leave
it out. A `pattern` beside it still applies. Zod writes one for `z.email()`,
`z.uuid()`, `z.iso.date()` and `z.iso.datetime()`, and none for `z.url()`. The
generated migration lists each format without a pattern: add a `pattern` where
the database has to hold it.

`better-supabase upgrade` moves the forms module to version 3 and rewrites
stored form versions. Rows written under the old checks can fail the new ones
when the migration validates them, so try it on a copy of production data.

## mcp-table-operations

A resource without `operations` loses its create, update and delete tools. Name
them in the table's `operations`, or set `tableOperations: "all"` to restore
every operation on every table.

## mcp-result-budget

Results are cut at `resultBudget`, 32,768 bytes by default; set it on the
server, a resource or a tool that needs more. Custom tool results are wrapped
in `<untrusted-data-{id}>` tags. Set `untrusted: false` only on a tool whose
result holds no stored or third-party text. Update code that parses the text
content; `structuredContent` stays plain.

## pg-net-http-post

1. Run `better-supabase upgrade` and generate the migration.
2. Render SQL you wrote with `cacheInvalidationSql` or `renderAutoEmbedding`
   again.
3. A plain HTTP, private or local URL is refused until its host is in the Vault
   secret `bsb_http_allow_hosts`, such as `127.0.0.1` on a local stack. Without
   it the queue tick, the cache trigger and the embedding drains skip with a
   warning, and the Workflow SDK dispatcher raises
   `WORKFLOW_DELIVERY_UNCONFIGURED`.
4. Keep `blocks["workflow-sdk"].options.timeout` at or below 60,000 ms, and
   make every value of `workflow_delivery_headers` a string.

## realtime-join-guard

Only for apps whose authorization provider grants a key on single records to
callers who lack it in the tenant. Set `permission: { key, guard: false }` on
those topics. Others get `REALTIME_JOIN_FORBIDDEN` from the client instead of
from the server.

## request-concurrency

Results and order do not change. `createSupabase(schema, { concurrency: Infinity })`
restores the old behavior, and `db.concurrency` on `createServer` and
`createNext` sets it per server. Doctor BS249 warns when `[api] db_pool` is
smaller than the requests one request may have in flight.
