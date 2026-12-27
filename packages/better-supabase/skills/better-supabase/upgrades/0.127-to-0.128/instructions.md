---
from: "0.127"
to: "0.128"
breaking:
  block-manifests: "A function under `sharedFunctions` can't call `operation_permission` or `data_lifecycle_credentials`."
  cli-error-format: "The CLI prints errors in a new format, and schema files have no version in their name."
  one-hashed-contract: "`gen` writes `contract.json` instead of `generated.meta.js` and `generated.functions.js`, and `gen.serverTables` is gone."
codemods: []
---

# 0.127 to 0.128

## block-manifests

For an app with `sharedFunctions` in its authorization provider, or with an
index or generated column that calls `operation_permission`. That function is
now `stable security definer`, and Postgres allows only `immutable` functions
in an index.

Search your SQL for both names. In a shared function, write the permission key
as a literal or use a `permissionFilters` helper. Change an index or column
before you run `better-supabase upgrade` and generate the migration.

## cli-error-format

For scripts and agents that read the CLI's `--json` errors; search for
`reason` and `userActionRequired`. The result of a run that succeeds, the exit
codes and the split between stdout and stderr are the same.

| Before                                                   | Now                                  |
| -------------------------------------------------------- | ------------------------------------ |
| `reason: "config_not_found"`                             | `error.code: "CLI.CONFIG_NOT_FOUND"` |
| `message`, `next`, `retryable`, `userActionRequired`     | the same names under `error`         |
| `type` (the docs URL)                                    | `error.docsUrl`                      |
| `data.suggestion`, `data.missing`, `data.choices`        | the same names under `error.meta`    |
| `data.effects`, `data.digest` of `confirmation_required` | the same names under `error.meta`    |

`data` on an error now holds only what the failed command returned.

Search for `better-supabase/schemas/` too, such as the `$schema` line of
`better-supabase.config.json`, and drop the version from the file name:
`config-v1.json` is `config.json`.

## one-hashed-contract

Remove `gen.serverTables` from `better-supabase.config.ts`; the config check
refuses it. Then run `better-supabase gen` and commit `contract.*` and
`contract.objects.json` beside `generated.ts`.

Imports of `generated.ts` stay the same. Search for direct imports of
`generated.meta` or `generated.functions`: read `schema.meta` and
`schema.meta.functions` instead. A bundler that copies files by name, such as a
Dockerfile or an Edge Function `static_files` list, needs `contract.json` and
`contract.js`.
