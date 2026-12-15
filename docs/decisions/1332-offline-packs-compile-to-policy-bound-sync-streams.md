# 1332: Offline packs compile to policy-bound sync streams

- Status: accepted
- Date: 2026-12-09
- Summary: Offline packs compile to one sync stream each, filtered by the tables' own select policies, and upload under a conflict rule per table
- Amends: [0926](0926-derive-the-powersync-stream-rules-from-the-offline-declaration.md),
  [1031](1031-declare-the-offline-joins-in-the-manifest.md)

## Context

Field service apps need a technician's whole day on the device: the jobs, their
parts, the task or customer each job is for, the asset, the worksheet and its
template, the signatures and part of the catalog. Housecall Pro and ServiceTitan
sync that set, and Zero and Electric both require the server to define what
syncs. better-supabase synced eight blocks offline, each through rules written
into `powersync streams` (ADR 0926, ADR 1031); the 365 other entities had no
offline path. A stream per block can't say "today's jobs of this technician and
what hangs off them".

PowerSync replicates past row-level security. A stream that only follows the
joins a pack declares could hand a device rows the user can't read online, and
block tables carry restrictive tenant scope policies besides their permissive
read policies. Block tables also take writes only through their functions, so
an upload can't write rows directly.

## Decision

`definePack` (`better-supabase/powersync`, `apiVersion: 1`) declares the tables
of a pack as `<block>.<table>` with logical columns, typed against the block
name registry, with `where` conditions, one `via` join to a parent table of the
pack, subscription parameters and a conflict rule per writable table.

`gen.powersync.packs` hands packs to `powersync streams`, which compiles each to
one stream in `src/cli/powersync/packs.ts`. Each table's filter starts from its
rendered select policies: every permissive branch a stream can state (a
`tenant_ids_with(key)` check, as active membership with a role that grants the
key under the roles model, or a user column, as `auth.user_id()`), kept only
when every restrictive policy admits it, joined with `OR`. The pack's
conditions and join are added with `AND`. A table with no statable branch fails
the compile. `schema.ts` gets `packTables`, the SQLite name and columns of each
pack table.

`packRoutes` turns a pack into upload routes for `createUploadConnector`: each
writable table replays through an app-supplied `write` (the block function) and
reads the server row through `read` for its rule (`last-writer-wins`,
`server-wins`, `merge` or `append-only`, with `after` for forms that become
final). A table without a rule refuses device writes. Entities a pack needs
declare `offline: "pack"`.

## Alternatives considered

- Filter by the pack's joins and tenant membership alone: simpler, but a table
  whose policy is narrower than tenant membership (`forms.review` on
  submissions, a signer on signatures) would sync rows the user can't read.
- Evaluate the policies in Postgres per subscription (a function the stream
  calls): sync streams can't call Postgres functions.
- Sync rules (the edition 1 format): streams carry subscription parameters and
  CTEs, which the day filter and the reader sets need.
- Compile to the SQLite, TanStack DB and Yjs engines too: they read what
  PowerSync syncs or keep their own tables, and none takes server-defined
  queries.

## Consequences

A pack can only sync rows the user can read, but sometimes fewer: a branch the
stream can't state is left out, and on the catalog permissions model only
own-row branches remain. `tenant_ids_with` also checks disabled tenants and
users, plan capabilities and support sessions, which PowerSync can't see; the
authorization version reconnect and session revocation cover those. A new
policy shape needs a translation in `accessTerm` before a pack can sync the
table. The conflict rules need the device to stamp the `by` column and, for
`server-wins` and `merge`, to track previous values.
