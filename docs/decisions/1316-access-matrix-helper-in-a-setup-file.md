# 1316: Define the access matrix helper once, in a committed setup file

- Status: accepted
- Date: 2026-12-08
- Summary: The access matrix helper is defined once, in a committed 000_ setup file the matrix files rely on
- Amends: 0105

## Context

`db verify --write-tests` (ADR 0105) wrote one pgTAP file per persona, and each
file created `extensions.bsb_attempt(text)` inside its own transaction and
rolled it back at the end. Two files that run at once on the same database then
insert the same `pg_proc` key, so the second waits for the first transaction to
end. `better-supabase db test` hid this, because its shards are separate
databases (ADR 1303), but `pg_prove -j` and any runner that shares one database
serialized on the helper.

On a scratch stack with 30 tables and 48 matrix files (4,248 assertions),
`pg_prove -j 4` showed 318 to 1,426 lock-wait samples (5 ms apart) per run and
took 2.4 to 6.6 s, against 1.7 to 2.2 s and no lock waits with the helper
defined once. No run deadlocked; the files waited on each other.

## Decision

`accessMatrixTests` returns a setup file first,
`000_access_matrix_setup.test.sql`, which creates the helper with `create or
replace function`, grants it to the API roles, asserts it exists with one pgTAP
test and commits. The persona files no longer define the helper. They start
with a `do` block that raises a clear error naming the setup file when
`extensions.bsb_attempt(text)` is missing.

The `000_` prefix sorts the file first, so `supabase test db` runs it before the
others, and `better-supabase db test` runs it once as a setup file before its
shards. `pg_prove -j` gives no order, so the docs tell users to run the setup
file alone before a parallel run.

## Alternatives considered

- Keep a fallback in each file that creates the helper when it is missing. A
  first parallel run on a fresh database would wait on the same `pg_proc` row
  again, and the definitions would drift apart over versions.
- Define the helper in `pg_temp` in each file. Each session has its own temp
  schema, so nothing is shared, but every file would still carry its own copy
  and every call would need the `pg_temp.` prefix.

## Consequences

The helper stays in the database after a test run, in the `extensions` schema,
which schema diffs and doctor treat as a platform schema. Matrix files written
by an older version, which use `create function` without `or replace`, fail
once the setup file has run; `db verify --write-tests` rewrites them all.
