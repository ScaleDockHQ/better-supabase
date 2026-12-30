---
from: "0.131"
to: "0.132"
breaking:
  block-manifests: "A function under `sharedFunctions` can't call `operation_permission` or `data_lifecycle_credentials`."
  database-policies: "`db diff` stops on a change that widens access, and `gatePlan` needs `deltas`."
  one-hashed-contract: "`gen` writes `contract.json` instead of `generated.meta.js` and `generated.functions.js`, and `gen.serverTables` is gone."
codemods: []
---

# 0.131 to 0.132

## block-manifests

For an app with `sharedFunctions` in its authorization provider, or with an
index or generated column that calls `operation_permission`. That function is
now `stable security definer`, and Postgres allows only `immutable` functions
in an index.

Search your SQL for both names. In a shared function, write the permission key
as a literal or use a `permissionFilters` helper. Change an index or column
before you run `better-supabase upgrade` and generate the migration.

## database-policies

`db diff` used to pass a plan that lets more people read or write rows: row
level security off, a dropped or loosened policy, a grant to `anon` or
`authenticated`, a view that stops being `security_invoker`. It now stops and
lists the changes. Read them, then run it with `--allow-access-widening`;
`--allow-data-loss` doesn't cover them. Don't add the flag to a script or to CI
without asking the user, because it accepts every later change too.

A caller of `gatePlan` from `better-supabase/create` passes the plan's `deltas`
and reads `widening` from the result.

## one-hashed-contract

Remove `gen.serverTables` from `better-supabase.config.ts`; the config check
refuses it. Then run `better-supabase gen` and commit `contract.*` and
`contract.objects.json` beside `generated.ts`.

Imports of `generated.ts` stay the same. Search for direct imports of
`generated.meta` or `generated.functions`: read `schema.meta` and
`schema.meta.functions` instead. A bundler that copies files by name, such as a
Dockerfile or an Edge Function `static_files` list, needs `contract.json` and
`contract.js`.
