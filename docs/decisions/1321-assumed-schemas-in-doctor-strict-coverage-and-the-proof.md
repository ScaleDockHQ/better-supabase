# 1321: Assumed schemas reach doctor, strict coverage and the proof

- Status: accepted
- Date: 2026-12-08
- Summary: Doctor, strict coverage and `db diff --prove` treat `sql.assumed` schemas as not the app's; the proof's pools survive the clone
- Amends: [1318](1318-scope-the-in-stack-plan-with-assumed-schemas-and-queues.md)

## Context

ADR 1318 gave `db diff` a scope, `database.sql.assumed`, built only from
pg-delta's policy. Three places still treated an assumed schema as the app's:

1. **Doctor.** Four rule files skip the platform schemas with their own lists,
   and none read `assumed`:
   - BS721 reported a declared view on an assumed table as "an object no file
     creates".
   - BS376 and BS377 held assumed objects against the migration history.
   - BS236 offered `doctor --yes` to validate constraints on another tool's
     tables.
2. **Strict coverage.** pg-delta's unmodeled scan (`unmodeled_kind`) is a
   catalog query that does not read the policy. An operator, text search
   configuration or statistics object in an assumed schema stopped a scoped
   diff, although the plan never touches it.
3. **The proof.** `db diff --prove` with a scope proves the plan; on a local
   stack it converges and keeps the rows of the assumed tables and queues.
   Cloning the stack ends every session on its database, though, and the pools
   `openPgPool` makes had no `error` listener, so an ended idle client exited
   the process. This was not specific to the scope.

## Decision

- The doctor rules read the names through `assumedSchemas`, which builds on
  `normalizeScope` from ADR 1318, and skip them wherever they skip the
  platform schemas. No rule gets its own matcher.
- An `unmodeled_kind` diagnostic stops the diff only if one of its objects lies
  outside the assumed schemas. The identities come from pg-delta's public
  `probeUnmodeledIdentitiesPinned`, read on the plan's pool, or after a cached
  plan on a pool opened for it, and only when such a diagnostic would block.
  Only the kinds pg-delta names as `schema.name` can be exempt (operators,
  operator classes and families, text search objects, statistics). Casts,
  languages, transforms and parameter ACLs belong to no schema and stay
  blocking. The warning stays among the diagnostics. This amends ADR 1318's
  statement that nothing filters on its own: this one decision does, because
  pg-delta's scan gives no policy hook.
- `openPgPool` attaches an `error` listener, as pg advises for pools whose
  idle clients can be ended. The pool replaces the client on its next query.

Pgmq queues need no doctor change: no rule reports queues other than an app
table's own `<table>_embed` queue.

## Rules checked and left alone

These rules query catalogs, but only for names the app's own config or files
name, so an assumed object cannot appear in them: BS735 to BS738 (declared
constraints only), BS363 and BS364, BS208, BS209, BS212 and BS225, BS248,
BS399, BS632 and BS637, BS732, the advisor helpers, and the module rules in
`modules.ts` (BS307 to BS324 and BS651).

## Consequences

- A scoped project no longer needs `--no-strict-coverage` for unmodeled objects
  in its assumed schemas, so coverage stays strict for its own schemas.
- pg-delta could make this unnecessary by running its unmodeled scan through
  the policy's `assumedSchemas`. When it does, the exemption goes.
