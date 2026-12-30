# 1462: The database records its contract

- Status: accepted
- Date: 2026-12-26
- Summary: A `database-signature` block stores the contract's storage hash; `contract stamp` makes migrations write it, and `contract verify` tells a mismatch from drift.
- Amends: 1461

## Context

ADR 1461 gives every build a hash of the schema it was generated for. The
database had no counterpart. `supabase migration list` compares file names, so
it can't see a policy changed in the dashboard, and it can't say whether an app
and a database belong together.

## Decision

The `database-signature` block adds `better_supabase.database_signatures` and
`sign_database(storage, previous)`. The newest row is the signature. No API role
can read or write it.

`contract stamp` ends the newest migration with a comment holding the `from` and
`to` hashes and a call to `sign_database`. Migrations stay plain files in
`supabase/migrations`, run by the Supabase CLI. `contract pending` answers what
a deploy runs from the stamps alone.

`contract verify` introspects the database and compares it with its signature
and the contract. `contract sign` covers a database that was live before the
block. It refuses to sign a schema that differs from the contract.

The signature is the storage hash and not the contract hash. A change to casing
or a relation name changes the contract hash without a migration, and would make
every database look out of date.

## Alternatives considered

- **Extend `db verify`.** That command checks RLS, grants and definer functions.
  Its result and its exit code already mean something else.
- **A comment on the schema.** It needs no table, but it keeps no history and
  shows up in schema diffs.
- **Refuse a migration whose `from` does not match.** Merged branches reach that
  state, and a failed deploy is a worse answer than a signature `verify` reports.
- **Store the object hashes in the row.** A stamp would grow to 73 kB on a
  schema with 263 tables. `contract.objects.json` names the objects instead.
- **Stamp in every command that writes a migration.** A stamp needs a replay,
  which takes about 24 seconds on this repository.

## Consequences

- A migration that two branches each stamped has to be stamped again after the
  merge. `contract stamp --check` finds it.
- The hash includes expressions as Postgres prints them. A contract emitted from
  the SQL files and a database on another major version can differ in text alone.
- Nothing checks the signature at runtime. `schema.meta.contract.storage` holds
  the app's side for an app that wants to.
