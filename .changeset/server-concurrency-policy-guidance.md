---
"better-supabase": minor
---

Breaking: each connection has at most 8 PostgREST requests in flight by default, and the server can set the limit.

- Breaking: `betterSupabase.executorOptions()` now sets `concurrency: 8`, so every connection `connect()`, the browser client and the server build sends at most 8 PostgREST requests at once; the rest wait in call order (ADR 1312). Results, their order and errors do not change. On a local stack, 8 was faster than no limit at every measured fan-out (50 and 200 reads from 1 and 4 request contexts, PostgREST pools of 2 and 10), and it cut the p95 of a request outside the fan-out by half or more. To keep the old behavior, pass `createSupabase(schema, { concurrency: Infinity })`. A bare `postgrestExecutor()` keeps no limit.
- `createServer` and `createNext` take `db.concurrency` and `db.readRetryDelayMs`, which replace the definition's values for the server's connections. A read replica gets its own limit of the same size, because it has its own pool.
- Four library fan-outs whose width grows with the data now run at most 8 calls at once: the subscriber check of `subjectReaders`, the per-row loads of a record list column, and `evaluate` calls in `outcomesOf` and `outcomesOfMany`. Order and error behavior stay the same.
- New doctor check BS249 warns when `[api] db_pool` in the Supabase config is smaller than the requests one request context may have in flight. It stays silent when the config sets no pool size.
- The docs and the `better-supabase` and `better-supabase-auth` skills teach tenant policies as `col = any(array(select fn()))` with an index that leads with the column, matching the generated SQL since 0.101. Doctor messages for BS205, BS206 and BS386 do too.
