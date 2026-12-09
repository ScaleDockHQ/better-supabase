---
"better-supabase": minor
---

Doctor now says when a check did not finish. A check that reaches its limit or cannot read what it needs reports BS252 with how much it checked of how much and how to finish it, and the JSON report carries the same facts in `incomplete` and `summary.incomplete`. BS252 is a hint by default and an error under `tooling.doctor.strict`. The BS427 render probe reports it when it reaches the new `tooling.doctor.probeBudgetMs` (20 seconds by default, `0` for no limit) or 400 trial renders, and says so when the first render of the blocks takes the whole budget. BS431 and BS503 report it when a key set does not answer within 5 seconds or cannot be read, and BS639 when it lists only 200 of the exempt tables.
