# Benchmark authenticated customer requests

Use a dedicated linked worktree on a topic branch. Run `pnpm install`,
`pnpm build:packages` and `pnpm supabase:start` there first. The benchmark
requires that worktree's running native stack, with the standard fixture
schema and users. It reads the stack identity and loopback URLs from
`supabase status`. It accepts no connection overrides and never resets the
database. Keep other workloads off this stack. A database advisory lock
excludes a second benchmark.

From the worktree root, preview the batches without contacting the stack,
then try 1,000 rows in four organizations:

```sh
node packages/better-supabase/scripts/bench-scale.ts --tier 10m --distribution spread --mode plan
node packages/better-supabase/scripts/bench-scale.ts --tier smoke --distribution spread --mode run
```

For the full run, allow space for the table, indexes, working files and WAL.
Run one dataset at a time:

```sh
for tier in 100k 1m 10m; do
  for distribution in hot spread; do
    node packages/better-supabase/scripts/bench-scale.ts --tier "$tier" --distribution "$distribution" --mode run || exit 1
  done
done
```

`run` replaces the previous benchmark customers, loads the requested rows
and measures them. `prepare` replaces and verifies the data and captures
plans without running the request matrix. `reuse` verifies an existing
dataset and runs the matrix without replacing it. The final dataset stays
on the stack. Repeat `run` to restore the original statuses after writes.
`pnpm db:seed:scale` has separate tiers for the example, including notes
and events. Do not combine those tiers with this benchmark.

## Fixture

Both distributions reserve 1,000 organizations and grant the local fixture
admin membership in them. `hot` puts all synthetic customers in one of them.
`spread` fills each with 100, 1,000 or 10,000 customers. The script checks
exact counts per tenant, separately from the ordinary example rows. It uses
the `ba5e0000-0000-4000-9000-` organization and `ba5e0000-0000-4000-a000-`
customer UUID ranges and a `bsb-customer-benchmark` metadata marker. It
retains the organization and membership rows across runs.

The loader commits at most 250,000 customers per batch. It suppresses the
search insert trigger inside that transaction to avoid one search document
or pending refresh per customer. Replacement removes indexed rows with the
normal triggers, then suppresses the search and notification delete triggers
within each bulk cleanup transaction. No notes or event streams are seeded.
The runner checks RLS, triggers and required indexes and runs `ANALYZE`.
Measured writes run with triggers on, outside import mode.

## Measurements

Each worker uses a locally signed `authenticated` token for its assigned
organization and the stack's publishable key. The spread run rotates tenant
groups across trials. It compares Supabase JS over PostgREST, the built
repository over the same transport, and a loopback Node HTTP route that
calls the repository and returns JSON. The route binds a worker to a fixed
caller and operation. Its timing includes HTTP and response parsing, not
Next.js, browser rendering, sign-in or uploading a batch file.

- `page` reads 25 customers ordered by name and id.
- `deep` seeks by unique synthetic name at 90% depth, capped at the last
  complete page. `offset` skips to the same depth or 10,000 rows, whichever
  is smaller.
- `search` matches one name with case-insensitive substring search on
  `customers`, not the separate search documents table. `count` requests
  the exact tenant total.
- `mixed` updates a status every fifth request and reads pages otherwise.
  `batch` upserts ten existing customers per request to keep counts stable.
  These are PostgREST upserts, not the import job pipeline.
- `miss` reads the first page through a new durable cache key for every
  request. The runner checks for a miss in the in-memory store.

Each path runs at 1, 4, 16 and 32 concurrent clients for three trials.
The starting path rotates. `cold` is the first request per fresh client,
including client creation. `warm` reuses the clients for at most 128
requests total. Neither phase flushes connection pools, OS or database
caches. Smoke runs one trial with 1 and 4 clients and eight warm requests.
Each phase stops scheduling after five seconds. Fetch timeouts are 12 seconds
to PostgREST and 13 seconds to the HTTP route. The runner stops starting
measurements after one hour per dataset. Setup and plans are separate.

The script prints the path of `tmp/scale/<tier>-<distribution>-<time>.jsonl`.
Each `sample` records attempts, errors, successes per second, nearest-rank
p50/p95/p99 milliseconds for successes, process CPU time and peak RSS sampled
at request completions. CPU and RSS cover the Node runner including the
route, not Postgres or PostgREST. Check sample sizes before interpreting
tail percentiles. A failed request makes the run exit nonzero.

`fixture` and `after` include relation sizes and cumulative database counters.
`plans` contains `EXPLAIN (ANALYZE, BUFFERS, SETTINGS, FORMAT JSON)` for
equivalent read SQL under the authenticated role and last populated tenant,
not PostgREST's generated SQL. A plan that exceeds 60 seconds records a
timeout. A missing `complete` record indicates an interrupted run.
