# 1464: Block manifests in the database

- Status: accepted
- Date: 2026-12-26
- Summary: Each block declares its tables and permission keys in its own `block_manifest_<block>()`, and the shared functions read those instead of being rebuilt from every installed block.
- Amends: 1461

## Context

`data_lifecycle_tables`, `request_subject_export`, `data_lifecycle_credentials`,
`data_restore_tables` and `operation_permission` were rendered from every
installed block. Two branches that each added a block produced a third body when
they met, which took a migration of its own. This repository has fourteen of
those `*_merge_feature_blocks.sql` files, 2.4 MB together. All fourteen recreate
`data_lifecycle_tables`, and ten recreate `request_subject_export`.

Added to a base of data-lifecycle, permissions, audit, organizations and
api-keys, 184 of the 203 optional blocks rewrote a function in another block's
file.

## Decision

A block's SQL file ends with `better_supabase.block_manifest_<block>()`. It returns
one JSON document: the block's name, its depth in the `requires` graph, the
tables that exports, restores, the purge, record exports and credential
revocation read, and the permission key per operation. A default is left out.

`better_supabase.block_manifests()` finds these functions in the catalog and
returns them, the blocks others reference first. The shared functions read it,
so their bodies hold only what the app configures. `operation_permission(op)`
reads the one manifest the name before the dot points at.

A manifest function with another owner than `block_manifests()` stops the call
(`LIFECYCLE_MANIFEST_OWNER`). Skipping it would leave its tables out of an export or
the purge without a word. Only the service role may call the manifest functions.

A block installed again under another name writes a second file, so that instance
has its own `block_manifest_<instance>()` with its own tables. Operations are
named after the block, so only the instance under the block's own name lists
them. An instance in `custom` mode writes no file: `block_manifests()` holds its
manifest instead.

`contract.objects.json` uses the same border: everything a block's file creates
is one entry, `block invoices`. The storage hash covers the objects without
their grouping, so it is the same for every way to list them. The grouping comes
from rendering the installed blocks, not from their files: one `gen` run writes
the contract before the files, so a new block would leave a stale contract.

`organization_credential_refs` reads only jsonb columns. `payment_accounts`
keeps a credential's name in a text column, and reading that as a ref stopped
every purge in an app with the payments block.

`purge_organization` reads the table list once. It called
`data_lifecycle_tables()` once per table per pass before.

## Alternatives considered

- **A migrations directory per block**, as in Prisma. The Supabase CLI applies
  only `supabase/migrations`, and a block's SQL is rendered from the app's own
  config (names, columns, permission keys), so a package can't ship finished
  migrations. A second runner would also need its own ledger and ordering.
- **A registry table that each block's migration fills.** Rows are data, and the
  schema diff doesn't capture data. A row someone deletes would take a table out
  of the purge silently.
- **Comments on tables.** They hold one string per object, and dumps and other
  tools rewrite them.
- **Drop the shared functions** and call one function per block. The purge needs
  an order over all blocks, so something must still list them.

## Consequences

- 52 of the 203 blocks still rewrite a function elsewhere: `fiscal_stamp` and
  `archive_fiscal_rows` (18 blocks), `seed_tenant_defaults` (15),
  `erase_data_subject` (14), `create_api_key` and `rotate_api_key` (4),
  `interactive_only` (3), `purge_expired_records` (3), `organization_overview`
  (2), `request_subject_export` (2: custom-fields and outbox) and a few with one
  block each. The fiscal, erase and seed bodies act on typed columns or call one
  function per block, and moving them to dynamic SQL is a change of its own.
- `data_lifecycle_tables()` takes about 38 ms with 211 blocks, against 34 ms
  before, and a lookup of one table 30 ms against 27 ms. `block_manifests()` is
  9 ms of that. It collects the manifests in a `jsonb[]`: appending to one jsonb
  document copied it for every block and took 36 ms. The purge reads the list
  once instead of once per table per pass. `operation_permission` takes about
  0.05 ms and is no longer `immutable`, so no index can use it.
- Both are off the list of helpers a shared function may call.
- The purge visits tables in an order derived from `requires`, not from the
  install order. With all 211 blocks it finishes in three passes, as before.
