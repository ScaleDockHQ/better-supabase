---
from: "0.127"
to: "0.128"
breaking:
  cli-result-v3: "The CLI prints errors as `cli-result-v3`."
codemods: []
---

# 0.127 to 0.128

## cli-result-v3

For scripts and agents that read the CLI's `--json` errors; search for
`cli-result-v2`, `reason` and `userActionRequired`. The result of a run that
succeeds, the exit codes and the split between stdout and stderr are the same.

| Before                                                   | Now                                  |
| -------------------------------------------------------- | ------------------------------------ |
| `reason: "config_not_found"`                             | `error.code: "CLI.CONFIG_NOT_FOUND"` |
| `message`, `next`, `retryable`, `userActionRequired`     | the same names under `error`         |
| `type` (the docs URL)                                    | `error.docsUrl`                      |
| `data.suggestion`, `data.missing`, `data.choices`        | the same names under `error.meta`    |
| `data.effects`, `data.digest` of `confirmation_required` | the same names under `error.meta`    |

`data` on an error now holds only what the failed command returned.
