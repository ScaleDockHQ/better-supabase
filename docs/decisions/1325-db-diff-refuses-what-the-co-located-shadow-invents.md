# 1325: `db diff` refuses what the co-located shadow invents

- Status: accepted
- Date: 2026-12-09
- Summary: `db diff` refuses default privilege changes, extension drops and grants in `public` that the co-located shadow invents, and `--prove` fails when the stack cannot be cloned
- Amends: [1317](1317-cache-the-in-stack-plan-on-a-catalog-row-version-fingerprint.md),
  [1318](1318-scope-the-in-stack-plan-with-assumed-schemas-and-queues.md)

## Context

`db diff` on a local pg-delta project plans with pg-delta's library (ADR 1317
caches that plan, ADR 1318 scopes it). The desired state loads into a shadow
from `provisionCoLocatedShadow`, which runs `create database ... template
template0` in the stack's Postgres. A Supabase database does not start from
`template0`: it has default privileges for `anon`, `authenticated` and
`service_role` in `public`, and preinstalled extensions such as `uuid-ossp`
and `pgcrypto`. The shadow has none of them.

On a stock local stack with two tables in `public`, where `supabase db diff`
and `supabase db schema declarative sync` report "No schema changes found",
the 0.103.0 plan held 28 statements, with and without the cache and with and
without `sql.assumed`: 10 `alter default privileges`, 16 revokes in `public`,
and `drop extension` for `pgcrypto` and `uuid-ossp`. A file that calls
`extensions.uuid_generate_v4()` could not load at all. Applying such a plan
removes `uuid-ossp` from the database.

No official package gives the co-located shadow that baseline:

- pg-delta 1.0.0-alpha.62 replays no default privileges into the shadow
  seed (by design), seeds only `orioledb` of the extensions, and its Supabase
  policy declares no baseline snapshot ("deliberately", per its source). Its
  own warning for the case says to plan "with an explicit --shadow".
- The Supabase CLI 3.5.0 plans against a separate Postgres from the Supabase
  image (`stack-ephemeral` in stack mode, with a cached baseline snapshot) and
  exposes neither that shadow nor its URL.

Copying Supabase's default privileges into the shadow by hand would be a
second copy of the platform's setup that drifts, and copying the stack's own
would hide a default privilege or extension the files dropped.

The proof had a separate gap: `--prove` copies the stack's database with
`create database ... template`, which needs no other session on it. On a
stack that runs pg_cron, the scheduler stays connected as the superuser
`supabase_admin`, which the `postgres` role cannot end, so the clone always
fails and the proof was skipped while `db diff` exited 0.

## Decision

1. `db diff` stops with `check_failed` and writes nothing when the plan holds
   a statement the shadow is known to invent: a `defaultPrivilege` action, an
   extension `drop`, or a grant or revoke whose object lies in a schema named
   by pg-delta's own `assumedDefaultGrants` (the grants the profile says the
   load database injects, `public` on Supabase). The check reads the action's
   `subject`, not its SQL. The error counts each kind, shows the first
   statements, quotes pg-delta's `unmanaged_member_acl` warning when it was
   emitted, and names the Supabase CLI commands to use meanwhile. A refused
   plan is not stored in the plan cache.
2. Every extension drop is refused. Narrowing to "an extension the files
   never name" is not sound: a file that stopped naming an extension plans
   the same drop as a preinstalled one.
3. `--allow-platform-statements` lets the plan through for someone who means
   to drop an extension or change default privileges.
4. A shadow load failure gets the same explanation and the first load errors
   instead of the bare "shadow load stuck".
5. `--prove` fails when the stack cannot be cloned, naming the sessions that
   held it, unless `--allow-unproven` is passed. Neither package offers a
   supported copy of a running stack (supabase/cli#7900,
   supabase/pg-toolbelt#603), so the docs say a stack with pg_cron cannot be
   proved this way.

## Consequences

- On a Supabase stack, `db diff` refuses every plan today, so the in-stack
  path and its cache are unusable there without a shadow that has the platform
  baseline. The docs and doctor advice point to `supabase db schema
  declarative sync`.
- The upstream issues were
  [supabase/pg-toolbelt#739](https://github.com/supabase/pg-toolbelt/issues/739),
  the co-located shadow cannot reproduce the platform baseline, and
  [supabase/cli#8041](https://github.com/supabase/cli/issues/8041), make the
  CLI's declarative shadow database available to pg-delta library callers.
  Supabase closed both as not planned on 2026-12-09: the baseline is the
  caller's to provide, as a separate disposable Postgres from the Supabase image
  whose URL goes to pg-delta as the shadow. `db diff` starts no such database,
  so the refusal and `--allow-platform-statements` stay. Revisit this decision
  if `db diff` gains a separate shadow.
- A deliberate grant or revoke in `public` in the files is refused too and
  needs the flag; the shadow's grants there cannot be told apart from the
  stack's.
- The live test `shadow-baseline.integration.test.ts` asserts today's
  behavior on the repo's stack behind `SHADOW_HAS_BASELINE = false`. When the
  shadow gains the baseline, it fails until that constant flips, and then a
  clean stack must plan nothing; this decision should be revisited then.
