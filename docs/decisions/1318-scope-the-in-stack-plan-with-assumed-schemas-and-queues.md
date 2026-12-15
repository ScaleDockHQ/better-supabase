# 1318: Scope the in-stack plan with assumed schemas and queues, and keep the fingerprint database-wide

- Status: accepted
- Date: 2026-12-08
- Summary: `db diff` leaves `sql.assumed` schemas and pgmq queues out of the in-stack plan, keys the cache on the scope and keeps the fingerprint database-wide
- Amended by: [1321](1321-assumed-schemas-in-doctor-strict-coverage-and-the-proof.md),
  [1325](1325-db-diff-refuses-what-the-co-located-shadow-invents.md)

## Context

`db diff` on a local pg-delta project plans from the running stack to the
schema files (ADR 1317). Every object in the stack that the files do not
declare is planned as a drop. A large consumer could not adopt the plan cache
for that reason: its database holds a schema that a sync engine creates at
runtime and pgmq queues that the app creates with `pgmq.create`, and the
library plan dropped both.

A reproduction on a local stack, with files that declare one table in `app`
and a database that also holds `stripe.customers` and a queue made with
`pgmq.create('stripe_events')`, printed this plan without the cache, with the
cache on a miss, and with the cache on the following hit:

```sql
select pgmq.drop_queue('stripe_events');
DROP TABLE "stripe"."customers";
DROP EXTENSION "pgmq";
DROP SCHEMA "stripe";
```

(The extension drop is there because those files did not declare `pgmq`; the
fixture in the test suite declares it.)

So the cache did not ignore a scope: the library path never had one. The
consumer's current path scopes these objects out only because it runs the
Supabase CLI's `declarative sync`, which compares the files with the
migrations, where runtime objects never appear. The library path compares
them with the live database, which is what makes it exact and what makes it
see these objects.

pg-delta 1.0.0-alpha.62 already has the vocabulary for "exists in the database,
not managed by these files". The Supabase profile uses it for `auth`,
`storage`, `pgmq` and the other platform schemas: a policy `filter` rule that
excludes the schema's objects, and `assumedSchemas`, which keeps excluded
objects as references so a managed object may depend on them and which
`seedAssumedSchemas` replays into the co-located shadow. Policies compose with
`extends`; a policy's own rules run before its parents', and the first matching
rule wins. `validatePolicy`, `flattenPolicy`, `supabasePolicy`,
`supabaseProfile` and the `IntegrationProfile` type are all public exports, and
pg-delta's own CLI builds custom profiles the same way from a profile file.

## Decision

### The option

`database.sql.assumed` takes `schemas` (exact names) and `queues` (pgmq queue
names, `*` allowed):

```ts
export default defineConfig({
  database: { sql: { assumed: { schemas: ["stripe"], queues: ["stripe_*"] } } },
});
```

`src/cli/plan-scope.ts` turns it into a profile. With nothing assumed it
returns `supabaseProfile` unchanged. Otherwise it returns a profile with the
same handlers, the id `supabase+assumed`, and a policy that extends
`supabasePolicy` with:

1. The three rules `supabasePolicy` uses for its own system schemas, with the
   assumed names: exclude every object whose identity schema is assumed,
   exclude the schema objects themselves, and exclude grants, comments and
   security labels whose target is in or is an assumed schema.
2. One rule that excludes pgmq queue intents
   (`kind: extensionIntent, ext: pgmq, intentKind: queue`) whose key matches a
   queue pattern.
3. `assumedSchemas` set to the assumed schema names, so pg-delta keeps their
   objects as reference-only and seeds them into the shadow. A declared view
   or foreign key on an assumed table loads; without the scope the same files
   fail with `shadow load stuck`.

Nothing here filters, plans or diffs on its own: the profile goes to
`planSchemaFiles`, and the proof under `--prove` uses the
`result.profile.proveOptions` pg-delta resolves from it. Because the policy
has `supabase` as an ancestor, pg-delta keeps applying the Supabase-only
parameter-ACL diagnostic filter (`policyOrAncestorHasId`). No request to
pg-delta is needed.

Schema names are exact because `assumedSchemas` compares names exactly. A glob
in `filter` with an exact list in `assumedSchemas` would hard-prune an object
that a declared view needs, so the config schema refuses `*` in a schema name.

### The cache key

The key's options part (ADR 1317, item 2) gains the scope, normalized (sorted,
without duplicates), together with the filter rules made from it and the
profile id. The rules are in the key, not only the names, because they are
better-supabase code: a later release that changes them would otherwise reuse
a plan made under the old rules, and the tool versions in the key cover
pg-delta and pg-topo, not better-supabase. A scope change between two runs
therefore misses, and changing it back hits the entry the earlier run stored.

### The fingerprint stays database-wide

The target fingerprint still covers every catalog of the database and the
extension tables pg-delta reads, the assumed schemas and the pgmq queue list
included. Narrowing it to the managed schemas would be correct only if nothing
outside the scope could change the plan, and here several things can:

1. **The shadow is built from the assumed schemas.** `seedAssumedSchemas`
   replays the target's assumed-schema objects into the shadow before the
   files load. A column added to `stripe.customers` changes the shadow, and a
   declared `select *` view or a foreign key to that table then loads
   differently. The desired state depends on the assumed schemas by
   construction.
2. **Cross-schema dependencies.** Declared objects may reference assumed ones
   (views, foreign keys, triggers that call a function in the assumed schema,
   columns of a type defined there). pg-delta resolves those edges against the
   whole extract; a changed or missing target changes diagnostics such as
   `dangling_edge` and can change the order of the plan.
3. **What belongs to no schema.** Roles, memberships, default privileges,
   extensions, event triggers, publications and settings are not inside any
   schema, so a schema-narrowed fingerprint would have to keep them anyway.
   The pgmq queue list is data in `pgmq.meta`, which pg-delta reads for every
   queue, assumed or not.
4. **Little to gain.** The database-wide fingerprint costs about 90 ms on 686
   tables (ADR 1317). Plain data writes in the assumed tables, such as a sync
   engine's upserts or a queue's messages, change no catalog row, and
   `VACUUM` and `ANALYZE` stay invisible through the in-place columns ADR 1317
   already handles. Only DDL in the assumed schemas (a sync engine's own
   migrations, a new queue) costs a miss, and that is rare and cheap compared
   with a wrong plan.

A change outside the scope therefore misses and plans again. The fresh plan
still leaves the assumed objects out, so the miss costs time, never a drop.

## Verification

`tests/integration/plan-cache.integration.test.ts` keeps the 17 rows of ADR
1317 and adds a scoped database: files that declare `app`, the pgmq extension
and a view on `stripe.customers`; a database that also holds `stripe` and a
runtime queue; and `assumed: { schemas: ["stripe"], queues: ["stripe_*"] }`.

| Row                                                        | Cache       | Plan                                        |
| ---------------------------------------------------------- | ----------- | ------------------------------------------- |
| No scope                                                   | not reached | the shadow load fails on the view           |
| Scope, first and second run                                | miss, hit   | empty, equal to a fresh plan                |
| Change outside the scope (a column, a new `stripe_` queue) | miss        | equal to a fresh plan, nothing in `stripe`  |
| Change inside the scope (a table in `app`)                 | miss        | drops `app.extra`, nothing in `stripe`      |
| Scope narrowed to `schemas` only, then restored            | miss, hit   | drops the queues only, then nothing assumed |

Each cached result is compared with a fresh plan of the same scope. pg-delta
reports its two `dangling_edge` warnings on `pgmq.meta` in either order from
one fresh run to the next, so the scoped rows compare diagnostics sorted.

## Measured

On this repo's own schema (686 tables, 255 files) on a local stack, with an
extra schema of 40 tables and 5 pgmq queues that no file declares, assumed as
`schemas: ["ext_sync"], queues: ["ext_q*"]`, median of three runs at a load
average of 14 to 31:

| Step                        | Median  | Runs                 |
| --------------------------- | ------- | -------------------- |
| Fingerprint only            | 78 ms   | 78, 145, 69 ms       |
| Plan without the cache      | 101.7 s | 56.4, 122.9, 101.7 s |
| Cold plan with the cache on | 63.9 s  | 63.9, 145.1, 50.7 s  |
| Warm hit                    | 143 ms  | 143, 159, 108 ms     |

The plan times move with the machine's load, as in ADR 1317; the fingerprint
and the hit do not. Without the scope the same plan held 46 statements on the
extra schema and queues (40 table drops, 5 `pgmq.drop_queue` calls and the
schema drop); with it, none.

## Alternatives considered

- **Narrow the fingerprint to the managed schemas.** Rejected for the reasons
  above: the shadow seed, cross-schema edges and schema-less objects make the
  plan depend on objects outside the scope.
- **Filter the plan's actions after planning.** Dropping the statements that
  touch assumed objects from pg-delta's result would reimplement its filtering
  and leave its ordering, diagnostics and proof computed for a different plan.
  Rejected.
- **A `--schema` include list, like `supabase db schema declarative sync`.**
  An include list makes every new schema unmanaged until someone adds it, and
  pg-delta has no include-only mode for the shadow seed. The exclude form
  matches what pg-delta does for the platform schemas.
- **A CLI flag instead of config.** The scope belongs to the project, not to
  one run, and a flag forgotten once would plan the drops. It stays in config.

## Consequences

- A project whose database holds runtime-created schemas or queues can use the
  library plan and its cache without planning their drops.
- Declared objects may reference assumed objects, which the library plan could
  not load before.
- Every existing cache entry misses once after the upgrade, because the key's
  options changed shape.
- The Supabase CLI path (migra, or a database that isn't local) ignores
  `assumed`; it diffs against the migrations, where runtime objects never
  appear.
- The doctor checks that skip the platform schemas (`PLATFORM_SCHEMAS` in
  `not-valid.ts`, `pg-topo.ts` and `pgdelta-traps.ts`) do not read `assumed`
  yet, so objects in an assumed schema may still show up in their findings.
