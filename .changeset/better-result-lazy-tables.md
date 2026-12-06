---
"better-supabase": patch
---

`withBetterResult` builds its view without defining one getter per table, so wrapping a `db` costs the same for a schema of 5 tables or 300. The table keys are read once per `db` on first use, and the view still lists every table in `Object.keys` and answers `in`.
