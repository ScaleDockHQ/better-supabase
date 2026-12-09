---
"better-supabase": minor
---

`better-supabase doctor` reports BS125: a `security definer` PL/pgSQL function that `authenticated` may run, takes a `uuid`, answers a missing record with a not-found raise or a `return`, and only then refuses the caller with `42501`. Such a function gives a caller who can't read the record's organization a different answer for another organization's id than for one that doesn't exist, so the caller learns that the id exists. The rule reads your own schema files and migrations; block functions are left out. No block function changes behavior in this release.
