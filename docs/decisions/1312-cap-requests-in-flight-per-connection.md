# 1312: Cap PostgREST requests in flight at 8 per connection

- Status: accepted
- Date: 2026-12-08
- Summary: Cap PostgREST requests in flight at 8 per connection, and cap the data-sized library fan-outs

## Context

`postgrestExecutor` has had a `concurrency` limiter since the executor retry
work, but nothing turned it on: `createServer` and `createNext` had no option
for it, and `betterSupabase.executorOptions()` left it out. A page or job that
fanned out reads sent all of them at once. PostgREST serves them from one pool
(`db-pool`, 10 in PostgREST itself, 2 on the Supabase CLI's native stack, set
by compute size on a hosted project), so the rest queued inside PostgREST, and
every other request of the app queued behind them. Four library call sites
also fanned out with an uncapped `Promise.all` whose width grows with the
data: one `can_subject_for` call per subscriber (`src/core/subject-readers.ts`),
one load per row of a record list page (`src/records/list.ts`), and one
`evaluate` per request in `outcomesOf` and `outcomesOfMany`
(`src/core/authorizer.ts`).

A limit that is too low slows a single wide fan-out; no limit lets one fan-out
starve the others. The default had to come from a measurement.

## Measurement

A local stack from Supabase CLI 3.5.0 (native runtime, the PostgREST it ships,
Postgres 17), one table of 200,000 rows with an index on the filter column and
an RLS policy, and reads of 100 rows each through `postgrestExecutor`. Each
cell fans out 50 or 200 reads from 1 or 4 request contexts at once, each
context with its own executor and limit, while a probe context without a limit
reads one page at a time. Five rounds per cell, medians reported; reads per
second over the whole fan-out, p95 of a single fan-out read, p95 of the probe.

Pool 2 (the native stack's default):

| Contexts × reads | No limit        | 4             | 8             | 16            |
| ---------------- | --------------- | ------------- | ------------- | ------------- |
| 1 × 50           | 323/s, 79 ms    | 562/s, 10 ms  | 591/s, 22 ms  | 582/s, 44 ms  |
| 1 × 200          | 295/s, 346 ms   | 590/s, 10 ms  | 614/s, 23 ms  | 657/s, 54 ms  |
| 4 × 50           | 244/s, 368 ms   | 558/s, 85 ms  | 347/s, 171 ms | 260/s, 355 ms |
| 4 × 200          | 197/s, 2,701 ms | 367/s, 161 ms | 264/s, 395 ms | 224/s, 690 ms |

Pool 10 (PostgREST's own default), two runs:

| Contexts × reads | No limit                      | 4                             | 8                             | 16                          |
| ---------------- | ----------------------------- | ----------------------------- | ----------------------------- | --------------------------- |
| 1 × 50           | 540 to 780/s, 39 to 53 ms     | 407 to 783/s, 7 to 21 ms      | 706 to 1,213/s, 8 to 15 ms    | 715 to 1,660/s, 9 to 51 ms  |
| 1 × 200          | 423 to 569/s, 204 to 252 ms   | 389 to 798/s, 7 to 22 ms      | 784 to 1,429/s, 9 to 20 ms    | 917 to 2,187/s, 11 to 27 ms |
| 4 × 50           | 350 to 584/s, 194 to 283 ms   | 648 to 1,935/s, 12 to 52 ms   | 717 to 1,137/s, 57 to 135 ms  | 394 to 669/s, 122 to 221 ms |
| 4 × 200          | 499 to 526/s, 772 to 1,033 ms | 1,160 to 1,809/s, 13 to 23 ms | 1,008 to 1,052/s, 67 to 72 ms | 483 to 543/s, 226 to 315 ms |

Each cell shows reads per second and the probe's p95. No run returned
`PGRST003`: no wait reached the 10 second `db_pool_acquisition_timeout`. The
machine ran other work at the same time, so absolute numbers vary between the
two pool 10 runs; the order of the columns did not.

## Decision

`betterSupabase.executorOptions()` returns `concurrency: 8` unless
`createSupabase(schema, { concurrency })` sets another value; `Infinity` turns
it off. Every executor `connect()`, the browser client and the server build
takes it. `ServerDbOptions` gains `concurrency` and `readRetryDelayMs`, which
replace the definition's values for the server's connections. A bare
`postgrestExecutor()` keeps no limit, so code that builds its own executor
decides for itself.

8 is the one value that was faster than no limit in every cell and kept the
probe's p95 at or under half of what it was without a limit. 4 was best when
several contexts fanned out on a small pool but up to two times slower than 8
for one context on a pool of 10. 16 was fastest for one context on a pool of
10 but about as slow as no limit once four contexts fanned out 200 reads each.

The four data-sized fan-outs go through `mapLimit` (`src/core/map-limit.ts`),
which keeps the result order and rejects with the first rejection like
`Promise.all`, at `FAN_OUT_LIMIT` (8). Doctor BS249 warns when `[api] db_pool`
in the Supabase config is smaller than the configured or default limit.

## Alternatives considered

Leaving the limit off and documenting a value: every app would keep the
measured slowest setting unless it read the page. A limit derived from the pool
size: the library cannot read a hosted project's pool size without a
Management API call, and the local value (2) says nothing about production. A
limit per server instead of per connection: it would make one tenant's wide
page wait for another tenant's requests.

## Consequences

This is a breaking change in behavior: a fan-out of more than 8 requests from
one connection now queues in the library instead of inside PostgREST. Results,
order and errors are unchanged. A job that needs more on a large pool sets
`db.concurrency`. A read replica has its own executor and so its own limit of
the same size. Revisit when PostgREST or supabase-js exposes the pool size to
clients, or when a hosted measurement shows a different best value.
