---
"better-supabase": minor
---

`better-supabase/database` adds `createDatabase()`, a client that can't run a query until you bind a role: `database.as(claims)`, `asAnon()` or `asService()`. Over direct Postgres the bound `db` has the repositories, a typed SQL builder (`db.$sql`) with joins, aggregates, subqueries, `with` queries, set operations and writes, streams through a server-side cursor, and `db.$transaction()` with savepoints. Over PostgREST it has the repositories, and the other lanes are a type error. Plugins such as `memberships` and `trash` scope every table in a `$sql` statement.
