# 1317: Cache the in-stack plan, keyed on the files and a catalog row-version fingerprint

- Status: accepted
- Date: 2026-12-08
- Summary: `db diff` reuses the in-stack plan while the files and a catalog row-version fingerprint of the stack are unchanged
- Amended by: [1325](1325-db-diff-refuses-what-the-co-located-shadow-invents.md)

## Context

`db diff` on a local pg-delta project plans in the running stack with pg-delta's
`planSchemaFiles` (`src/cli/in-stack-diff.ts`). Each run creates a shadow
database, loads every schema file into it, extracts the target and the shadow,
and plans. On this repo's own schema (686 tables, 2,645 indexes, 2,544 policies,
255 files) one plan takes about 36 seconds, and a run that changes nothing pays
all of it again.

Plan row B24 asked to cache pg-delta's desired-state snapshot and call
`loadSnapshot` and `plan`. That does not give the same plan: in 1.0.0-alpha.62,
`planSchemaFiles` seeds the shadow from the target's assumed schemas, probes
unmodeled drift between the two databases and settles the plan on the shadow.
Repeating those steps ourselves would reimplement pg-delta's internals, which the
official-packages rule forbids. What stays inside the rule is to keep the whole
result of `planSchemaFiles` and serve it again only when every input that
decides it is unchanged. The inputs are the files and the options, which are
cheap to hash, and the target database, which is not.

## Decision

`inStackDiff` keeps the output of each `planSchemaFiles` call in
`node_modules/.cache/better-supabase/plans/plans.json` (the disk store of ADR
1308, the last 4 entries) and returns it when the key matches. The plan is
stored with pg-delta's own `serializePlan` and read with `parsePlan`; the load,
target and drift diagnostics and the skipped statements are stored as the JSON
pg-delta returned. Renames, data loss and strict coverage are still decided on
every run from the stored plan, so `--allow-data-loss`, rename hints and
`--no-strict-coverage` never need a new plan.

### The key

A SHA-256 over:

1. Every schema file passed to pg-delta, by path and content, in load order.
2. The options of the call: the profile id, `renames: "prompt"`,
   `seedAssumedSchemas`, and the accepted rename pairs as stable ids.
3. The installed `@supabase/pg-delta` and `@supabase/pg-topo` versions (read
   from their `package.json` with `module.findPackageJSON`), the CLI version,
   the store format version and the Node.js version.
4. The target fingerprint below. It holds the Postgres build (`version()` and
   `server_version_num`), so a new major or minor plans again.

### The target fingerprint

`src/cli/cache/target-fingerprint.ts` runs two queries in one read-only,
repeatable-read transaction on the target, as the role pg-delta connects with:

- **Catalog row versions.** For every heap table in `pg_catalog` (listed from
  `pg_class` at run time, so a catalog a new major adds is included), the row
  count and an MD5 of every visible row's `ctid` and `xmin` in `ctid` order.
  Three tables are left out because pg-delta never reads them and they change
  without DDL: `pg_statistic`, `pg_statistic_ext_data` and `pg_largeobject`.
  The shared catalogs `pg_database`, `pg_shdepend`, `pg_db_role_setting` and
  `pg_subscription` count only the rows of the current database (and the
  cluster-wide rows of `pg_shdepend` and `pg_db_role_setting`), so the shadow
  databases and pgTAP copies other commands create on the cluster do not change
  it. `pg_authid` and `pg_auth_members` are counted whole: roles are cluster
  wide and the shadow load sees them. `pg_authid` is digested by the content of
  each row (`t::text`, ordered) instead of its row version: on a Supabase stack
  every plan of a large schema rewrites the `postgres` role's row with the same
  values (seen on this repo's schema: one new `ctid` and `xmin`, every column
  and the password hash unchanged), which made every run miss. The table holds
  one row per role, so the content costs no more than the row versions.
- **Data that pg-delta reads outside the catalog.** The same row-version digest
  of `cron.job` when pg_cron is installed, `part_config` and `part_config_sub`
  in pg_partman's schema, and `meta` in pgmq's schema. These are the only
  non-catalog relations pg-delta 1.0.0-alpha.62 queries
  (`policy/extensions/*.js`).
- **The cluster.** `version()`, `server_version_num`, the system identifier,
  the database oid, `current_user`, the transaction id epoch, an MD5 of every
  setting's `reset_val`, and an MD5 of `pg_available_extension_versions`, which
  pg-delta joins for extension versions and which the shadow load uses.

Rows come back ordered by part, because the union can run as a parallel
append that returns its parts in any order. A table that cannot be read fails
the query, and the run plans without the cache.

### Why an equal fingerprint means an equal plan

Postgres writes every transactional insert or update of a row as a new tuple
version stamped with the writing transaction's id (`xmin`), at a `ctid` no live
tuple holds. A transaction id is never reused within an epoch, and the epoch is
in the fingerprint. So if the set of visible `(ctid, xmin)` pairs of a table is
the same at two moments, no row was inserted, updated or deleted between them:
a new version would carry a transaction id the first set cannot hold, and a
deleted row would leave the set. Freezing keeps the raw `xmin` (checked on 17),
and `VACUUM FULL` or `CLUSTER` on a catalog moves rows, which is a miss, never a
stale hit. For `pg_authid` the digest is the rows' content, so an equal
digest means equal rows directly.

The only catalog writes that skip this are Postgres's in-place updates. On
Postgres 17 they write planner statistics and freeze horizons (`relpages`,
`reltuples`, `relallvisible`, `relfrozenxid`, `relminmxid`), clear
`relhasindex`, `relhasrules` and `relhastriggers` after the objects themselves
are gone, and write `datfrozenxid`, `datminmxid`, `datconnlimit` and
`dathasloginevt`. pg-delta reads none of these columns. `index_set_state_flags`
(`create index concurrently`) is transactional since Postgres 12; the test on
17 shows a new `xmin` on the `pg_index` row.

A fresh plan is a function of the files, the options, pg-delta's and pg-topo's
code, the target's catalog and the extension tables above, the server build,
its settings and available extensions, and the shadow, which is created from
`template0` and sees the cluster's roles. Each of these is in the key. Two fresh
plans of the same inputs are byte for byte the same (checked on this repo's
schema, 3.97 MB of plan and diagnostics).

### Races and what is stored

The fingerprint is taken before the plan and again after the shadow is dropped.
The entry is written only when the two match, so DDL that lands while pg-delta
plans, or roles a schema file creates in the shared catalog, leaves no entry.
`--prove` needs the extracts of a fresh plan and always plans. `--no-cache` on
`db diff` reads and writes no entry, and `cache purge` deletes the file. A hit
creates no shadow database and opens no pg-delta pool.

### What the cache does not cover

These are not detected, so `--no-cache` is the way to plan against them:

- An extension's install script replaced on disk under the same version and the
  same Postgres build.
- A change to `template0`.

A pg-delta release that reads another relation outside the catalog, or one of
the in-place columns, changes the key (its version), so it never reads an old
entry. `tests/cli/cache/target-fingerprint.test.ts` lists those reads in the
installed pg-delta and fails when the list changes, so a bump has to review the
fingerprint.

## Measured

`packages/better-supabase/scripts/bench-plan-cache.ts` on this repo's schema
(255 files, 686 tables, 2,645 indexes, 2,544 policies) against a local stack
on Postgres 17.11, Node 26, five runs each, with the machine's load average
between 17 and 25. Each run measures the fingerprint alone, a plan without the
cache, a cold plan with an empty cache (fingerprint, plan, second fingerprint,
write), then a warm run on that cache.

| Case                     | Median | Runs (ms)                               |
| ------------------------ | ------ | --------------------------------------- |
| Fingerprint only         | 92 ms  | 191, 76, 106, 47, 92                    |
| Plan without the cache   | 75.8 s | 75,819, 58,319, 76,969, 49,609, 76,677  |
| Cold, cache on but empty | 53.4 s | 58,074, 53,395, 40,204, 117,374, 37,385 |
| Warm hit                 | 154 ms | 154, 481, 89, 293, 91                   |

Every warm run was a hit. The plan times move with the load: an earlier plan
on the same stack with a load average near 14 took 36.4 and 36.5 seconds. The
cold run costs two fingerprints more than a plan, which is noise next to the
plan. Of the fingerprint, the catalog digest is about 20 ms and
`pg_available_extension_versions` about 50 ms, because it reads every control
file. The stored entry for this schema is 4.0 MB, almost all of it pg-delta's
diagnostics.

## Alternatives considered

- **A content digest of the catalog tables pg-delta reads.** It is exact for
  the columns it hashes, but it has to name every column pg-delta reads in
  every release, and hashing the row text of `pg_attribute`, `pg_proc`,
  `pg_depend` and `pg_description` costs more than the row versions. The
  existing introspection fingerprint (`src/cli/introspect/fingerprint.ts`) is
  of this kind and is tailored to what `gen` reads, not to pg-delta.
- **`pg_stat_database` counters or the newest `xmin` per catalog.** The counters
  move on every write to any table and reset with the statistics, so every run
  misses. The newest `xmin` with a row count is 40 % cheaper (12 ms against
  20 ms) but can return a stale plan: a transaction that took its id before
  the last committed one can replace a row (one delete, one insert) after the
  fingerprint was taken, and neither the count nor the newest `xmin` moves.
- **An event trigger that bumps a version on DDL.** Event triggers do not fire
  for roles, role memberships, databases, tablespaces or event triggers, nor
  for writes to `cron.job`, and installing one adds an object to the
  database that pg-delta then sees and plans. It cannot be made complete.
- **Cache the desired snapshot and call `plan` directly.** It skips the drift
  probe and the shadow seeding, so it does not give the plan `planSchemaFiles`
  gives, and it rebuilds pg-delta's frontend.

## Consequences

A `db diff` that changes nothing serves the stored plan after two queries. Any
DDL on the stack, a changed schema file, or a pg-delta, pg-topo, Postgres or CLI
upgrade plans again. Temporary tables created by other sessions also change the
fingerprint, which costs a plan, never correctness. Supabase closed the request
for a change token of pg-delta's own read set as not planned
(supabase/pg-toolbelt#737), so the fingerprint and its guard test stay. Revisit
when pg-delta accepts a cached target extract.
