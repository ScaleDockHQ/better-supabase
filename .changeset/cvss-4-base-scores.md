---
"better-supabase": minor
---

The advisories block scores CVSS 4.0 vectors with FIRST's MacroVector lookup, next to 3.0 and 3.1. `parseCvss` now always returns `baseScore` and `severity`. When OSV gives a vulnerability both a 3.x and a 4.0 vector, the block keeps the 3.x one, because a CSAF 2.0 advisory cannot carry a 4.0 score.
