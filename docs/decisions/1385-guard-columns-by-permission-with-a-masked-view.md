# 1385: Guard columns by permission with a masked view and a write trigger

- Status: accepted
- Date: 2026-12-11
- Summary: Columns are guarded by permission with a masked read view and a write trigger, and a provider's views and field writes replace ours

## Context

Row level security decides which rows a member reads. Salaries, cost prices,
margins, IBANs and national ids need a second question: which columns of those
rows. Column grants answer it per Postgres role, not per permission in a tenant.
`custom-fields` hides sensitive values behind a permission and `field-encryption`
keeps columns encrypted at rest, but an ordinary column has no per-permission
projection. App `columnGroups` (ADR 0216) guard writes only.

The authorization provider contract already has `fieldWrites` and `fieldViews`,
and `providerReads` reads a table through a provider's masked view and puts the
caller's per-field decisions on each row. No block honoured them, and an app
without a provider had no equivalent.

## Decision

A new `field-access` block guards columns of a record type. `blocks["field-access"].on`
names, per record type, columns with a `read` key, a `write` key (default `read`)
and an optional `mask`.

- Reads: the module renders `<table>_masked`, a `security_invoker` view that
  returns each row with the columns the caller may not read set to their mask,
  plus a `field_access` column with the caller's `{ read, write }` per column.
  The row is built with `jsonb_populate_record`, so the view needs no list of the
  table's columns. `masked_record(type, id)` reads one record through it for
  assistant and MCP tool results, and `fieldAccessViews` gives `providerReads`
  the same table-to-view map a provider would, so the plugin works without one.
- Writes: a `before insert or update` trigger raises `42501` with the hint
  `field-not-writable` when a signed-in caller changes a guarded column without
  its key in the row's tenant. It skips the service role and the table owner,
  like the `columnGroups` trigger.
- Provider: a table in the provider's `fieldViews` is read through that view and
  gets no view of ours. A column the provider lists in `fieldWrites` gets no
  trigger of ours, and app `columnGroups` skip the groups the provider covers.
  The module context gained `ctx.fieldViews(table)` beside `ctx.fieldWrites`.

The keys are the app's own. The block asks the same `can` check every block uses,
so it runs with the built-in roles and with a provider, and it never names an
authorization library.

## Alternatives considered

- Column grants per role. They can't depend on a permission in a tenant, which
  is why ADR 0216 used a trigger.
- A repository projection only. It protects reads through the client but not
  through PostgREST or an RPC function.
- A view owned by the migration role, with the base columns revoked from
  `authenticated`. It would make a direct read impossible, but a block can't know
  the columns of another module's table, and column revokes do nothing under a
  table-level grant. The view runs with the caller's rights, and apps hide the
  base table from the Data API instead.
- Per-row masks. A mask depends on the permission, not on the row.

## Consequences

An app guards a salary with one `on` entry and gets the masked read path, the
decisions for forms, and a database-level write guard. Reads are enforced only
for callers who read through the view, so the docs tell apps to expose the view
and not the table. The view evaluates the permission check for each row, which a
large list should keep in mind. A guarded column with a non-null default can't be
inserted by a caller without the key. We revisit if a block needs strict
database-level read refusal, which needs a convention for the base table's
grants.
