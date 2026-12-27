---
from: "0.127"
to: "0.128"
breaking:
  cli-error-format: "The CLI prints errors in a new format, and schema files have no version in their name."
  database-policies: "`db diff` stops on a change that widens access, and `gatePlan` needs `deltas`."
codemods: []
---

# 0.127 to 0.128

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

## database-policies

`db diff` used to pass a plan that lets more people read or write rows: row
level security off, a dropped or loosened policy, a grant to `anon` or
`authenticated`, a view that stops being `security_invoker`. It now stops and
lists the changes. Read them, then run it with `--allow-access-widening`;
`--allow-data-loss` doesn't cover them. Don't add the flag to a script or to CI
without asking the user, because it accepts every later change too.

A caller of `gatePlan` from `better-supabase/create` passes the plan's `deltas`
and reads `widening` from the result.
