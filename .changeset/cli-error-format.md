---
"better-supabase": minor
---

**Breaking:** the CLI prints errors in the same format as the runtime, `SerializedError` from `better-supabase/errors`.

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

**Breaking:** the files under `better-supabase/schemas/` have no version in their name: `config-v1.json` is `config.json`, `doctor-report-v1.json` is `doctor-report.json`, and the same for the rest. The older `ai-message-v1.json` and `snapshot-v2.json` are gone. Pin a schema with the package version, as in `https://unpkg.com/better-supabase@<version>/schemas/config.json`. New migrations are named `<stamp>_better_supabase_<kind>_<hash>.sql`, without `v2-` before the hash; the ones you have keep their name.
