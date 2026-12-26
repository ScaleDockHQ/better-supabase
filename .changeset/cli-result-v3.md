---
"better-supabase": minor
---

**Breaking:** the CLI prints errors as `cli-result-v3`, with the same envelope as the runtime. `cli-result-v2.json` is gone.

| Before                                                      | Now                                                                 |
| ----------------------------------------------------------- | ------------------------------------------------------------------- |
| `reason: "config_not_found"`                                | `error.code: "CLI.CONFIG_NOT_FOUND"`                                |
| `message`, `next`, `retryable`, `userActionRequired`        | The same names under `error`                                        |
| `type` (the docs URL)                                       | `error.docsUrl`                                                     |
| `data.suggestion`, `data.missing`, `data.choices` and so on | `error.meta.suggestion`, `error.meta.missing`, `error.meta.choices` |
| `data.effects`, `data.digest` of `confirmation_required`    | `error.meta.effects`, `error.meta.digest`                           |
| `data` mixed error details with the command's result        | `data` holds only what the failed command returned                  |

New in `error`: `severity`, `why` and `fix`. Exit codes, `status` and the split between stdout and stderr stay the same, and so does the result document of a run that succeeds.

Every command now has a JSON Schema for its `data` under `better-supabase/schemas/cli-data/`. `better-supabase <command> --help --json` gives its URL in `data`.
