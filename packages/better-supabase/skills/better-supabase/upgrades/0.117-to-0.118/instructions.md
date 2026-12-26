---
from: "0.117"
to: "0.118"
breaking:
  payment-provider-3: "`PaymentProvider` is `apiVersion: 3` with unversioned inputs."
  embedder-2: "`Embedder` is `apiVersion: 2` and returns an `EmbedResult`."
  purge-aliases-removed: "The old names of `purge` are gone."
  missing-tenant-error: "A tenant query without a tenant fails instead of returning no rows."
  agent-runtime-permissions: "`createAgentRuntime` refuses tools without an authorizer or a public permission."
  exact-number-codecs: "`int8` and `numeric` columns read as strings."
  comments-page-cursor: "`comments.page` pages by `sentAt`."
  snapshot-3: "Only snapshot version 3 is accepted."
  generator-api-3: "A generator plugin targets `apiVersion: 3`."
codemods: []
---

# 0.117 to 0.118

## payment-provider-3

`PaymentProviderV2` and `PaymentProviderV3` are gone: import `PaymentProvider`.
For a provider you wrote yourself, set `apiVersion: 3` and follow the type
errors. `@better-supabase/mollie` now rejects fees and mandates it can't
handle, which it used to ignore.

## embedder-2

In `knowledge`, `memory` and `search`, set `apiVersion: 2` and return
`{ embeddings, usage }` from `embed`.

## purge-aliases-removed

`tasks.remove`, `deals.remove`, `remove_initiative`, `delete_task`,
`delete_deal` and the `*.deleted` events of those records no longer exist. The
table under `purge-renames` in the 0.108 to 0.109 step has the new names.

## missing-tenant-error

`membershipsExtension` defaults `onMissing` to `"error"`. Pass the tenant, pass
`{ allTenants: true }` on an admin call, or set `auth.tenant.onMissing: "skip"`
to keep the old behavior.

## agent-runtime-permissions

Pass an `authorizer` or `authorizeTool` with a `permissions` entry per tool,
and `false` for a tool that needs no permission.

## exact-number-codecs

Numbers above 2^53 were rounded. Change the code that does arithmetic on these
columns, or set `gen.codecs: { int8: "number", numeric: "number" }` to keep
numbers. Run `better-supabase gen` and let the type checker find the uses.

## comments-page-cursor

Drop cursors a client stored before the upgrade.

## snapshot-3

If you commit a snapshot, run `better-supabase gen --save-snapshot` against the
database and commit the result.

## generator-api-3

Only for generators you wrote. Metadata and models are scoped by schema, and
`input.provenance` says where they came from. The Generators docs page has the
move from version 2. `gen` now records which task owns each file in
`.better-supabase/gen-manifest.json`; commit it.
