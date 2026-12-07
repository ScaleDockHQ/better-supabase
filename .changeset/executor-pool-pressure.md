---
"better-supabase": minor
---

`postgrestExecutor` sends a read once more, after a short random wait, when PostgREST answers with `PGRST003` because no pool connection was free, and takes a `concurrency` option that caps the requests one executor has in flight.
