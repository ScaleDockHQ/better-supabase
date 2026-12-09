---
"better-supabase": minor
---

Doctor now says when a check did not finish. A check that reaches its limit or cannot read what it needs reports BS252 with how much it checked of how much and how to finish it, and the JSON report carries the same facts in `incomplete` and `summary.incomplete`. BS252 is a hint, and an error under `tooling.doctor.strict`. The BS427 render probe reports it when it reaches `tooling.doctor.probeBudgetMs` (20 seconds by default, `0` for no limit), BS431 and BS503 when a key set does not answer within 5 seconds or cannot be read, and BS639 when it lists only 200 of the exempt tables. The BS427 probe now tries each entry once and renders again only the modules a removal changes, so it finishes on large configs well inside its limit.
