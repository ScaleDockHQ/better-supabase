---
"better-supabase": minor
---

`explainQueries(db, run, options)` returns the Postgres plan of every request a callback sends, through the db's plugins and without reading or writing rows. It takes the `EXPLAIN` options (`analyze`, `verbose`, `settings`, `buffers`, `wal`, `format`), refuses `analyze` on writes, and hints at `db-plan-enabled` when PostgREST serves no plans.

A call whose signal comes from `AbortSignal.timeout()` now fails with `timeout` instead of `aborted`. PostgREST's `PGRST000` to `PGRST002` (the database is unreachable) map to `network`, and `PGRST003` (no pool connection in time) maps to `timeout`.

The PostgREST executor passes `retry` to reads only, so a write is sent once on any client.
