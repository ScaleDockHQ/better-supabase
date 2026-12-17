# 1303: Reset and test from template databases in the local stack

- Status: accepted
- Date: 2026-12-07
- Summary: Local resets swap in a template database, and pgTAP files run on template copies in parallel

## Context

`supabase db reset` replays every migration and seed file. On a project with
several hundred migrations it takes about a minute, and every test run or
schema change that needs a clean database pays it again. `supabase test db`
runs pgTAP files one after the other in `postgres`, and it fails a file that
prints nothing for about six minutes (supabase/cli#8001). The Supabase CLI has
no snapshot or template reset (supabase/cli#7900) and no `--jobs` for
`test db` (supabase/cli#8000).

Postgres copies a database in under a second with
`create database ... template ... strategy file_copy`, as long as nobody is
connected to the source.

## Decision

After each real reset, `better-supabase db reset` keeps a template database
named after a hash of the migrations, the seed files, the bucket folders and
`[storage.buckets]`. When the hash matches, it swaps `postgres` for a copy of
the template and restores what a copy leaves out: the owner, the grants, the
database settings and the comment. It waits for REST, Auth and Storage with
`@supabase/supabase-js` calls, and runs `supabase seed buckets` when a bucket
seed file's row came back without its file. Only the swap itself is new code,
on plain Postgres, because the CLI has no command for it. `--full` and a
missing template run `supabase db reset` and save a new template.
`db template save|ls|drop` manage the templates
(`src/cli/db-reset.ts`, `src/cli/database-template.ts`).

`better-supabase db test` runs pgTAP files with `psql` on one copy per shard.
The `000_*` setup files run once and every shard copies the result, so shared
helpers are installed once. Files run slowest first from one queue, with a time
per file and a line every minute (`src/cli/pgtap/runner.ts`). The database
workflow runs `supabase/tests/database` with it; every file there rolls back,
so the order and the shard do not matter.

## Alternatives considered

- A `pg_dump` snapshot restored with `pg_restore`: correct, but a restore of a
  large schema takes as long as the migrations, and `baseline` already covers
  a fresh stack.
- `supabase test db` behind a wrapper: it cannot shard, and it has no hook to
  install helpers once.
- A clone per Vitest worker in `better-supabase/testing`: PostgREST, Auth and
  Storage only serve `postgres`, so a clone only helps SQL-only tests, which
  `withRollback` already isolates. Dropped.
- A clone for typed seed loading: seeding writes to `postgres` that the services
  read, so a clone would not be the database the app sees. Dropped.
- A clone per integration test file in this repo: the suites call REST and Auth
  as well as SQL, and those services only serve `postgres`. Dropped.

## Consequences

A reset that matches a template takes seconds. The swap ends every session on
`postgres`; the services reconnect, and Realtime can miss a subscription made
in the first seconds. Storage files live outside the database, so objects
other than bucket seed files can come back without a file; `--full` restores
them. A real `supabase db reset` removes the templates, and the command saves a
new one after it. Revisit when the Supabase CLI ships snapshots.

Revisited on 2026-12-15 for `supabase test db --jobs` in CLI 3.6.0, on this
repository's 360 files on a shared Apple Silicon machine: one job took 84
seconds and passed; four jobs took 23 to 30 seconds and deadlocked in two of
three runs, because every file runs in `postgres`; `db test` with four shards
took 44 seconds, copies included, and passed. The runner stays. CLI 3.6.0 also
fixes the six-minute limit (supabase/cli#8001): a file silent for seven minutes
passes. The nightly scale files run through `supabase test db` again since the
floor moved to 3.6.0 (ADR 1291), and `db test` no longer warns about slow files.
