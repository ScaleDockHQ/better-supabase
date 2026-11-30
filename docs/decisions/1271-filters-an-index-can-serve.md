# 1271: Write block filters that an index can serve

- Status: accepted
- Date: 2026-11-30

## Context

A query audit of an app that adopts most SaaS blocks traced every block
function and RLS policy through the Postgres parser and compared each filter
with the indexes on its table. On Postgres 17 an index serves a filter only
from its first column, and never for `is not distinct from` or for a column
cast to text. Three patterns made block functions read whole tables:

- A nullable tenant matched with `tenant_id is not distinct from v_tenant`,
  in `send_notification`, `emit_event`, `enrollment_ensure`, `receive_webhook`,
  the usage quotas, attachments, templates and nine more functions.
- A text id compared as `x."id"::text = subject_id`, in every
  `*_updated_at` import function, the accounting `source_id` readers, the
  subject checks, share links, guests, tax, ledger and drive reads.
- Child tables indexed on `(tenant_id, parent_id)` for the composite foreign
  key, while the functions that build a parent's JSON read the children by
  the parent alone: bank matches, payment batch items, BOM components,
  production consumptions, pick lists and lines, compliance evidence and
  tasks, incident updates, care plans, appraisals, commissions, funding,
  maintenance plan parts, and relations by source or target.

`search.watch` triggers read the watched subject by its `via` column alone,
so inserting a customer read every order of every tenant in an app whose
order index starts with the tenant.

## Decision

`notDistinct(column, value)` in `src/sql/shared.ts` renders
`(column = value or (column is null and value is null))`, which the planner
answers with two index scans. The functions above use it in `where` and `on`.

Id comparisons go through `better_supabase.try_column_type(value,
(null::table).column)`, which casts the text once to the column's type. The
subject helpers (`registeredIdMatches`, `subjectIdMatches`, `shareLinkRow`)
use it when no `idType` is configured, so apps get it without config.

The modules add parent-leading indexes for the child lookups above, a
`(subject_type, subject_id)` index on attachments, conversations,
acknowledgement assignments, moderation items and share links, list indexes
for stock levels, form submissions and reminders, a user index on
`subject_user_state`, and a position index on an app-owned outbox table.
`search.watch` also matches the tenant column when both tables have it with
the same type.

`scripts/check-query-indexes.ts`, run by `check:naming`, counts both filter
patterns in the rendered modules against `scripts/query-index-baseline.json`,
which only shrinks.

## Alternatives considered

- Reorder the child indexes to `(parent_id, tenant_id)`. That saves an index
  per child table, but `create index if not exists` keeps an installed index
  under the same name, so every app would need a rename and a drop. Adding
  indexes under new names works for both the declarative and the migration
  workflows.
- Pass the tenant into every child lookup. Many readers build JSON from a row
  they already hold and have no tenant variable at hand; the index is the
  smaller change.
- Cast the parameter instead of the column (`x.id = $1::uuid`). A malformed id
  would raise instead of matching nothing, and the column type is not known
  for app subjects without `idType`.

## Consequences

The listed functions use an index on Postgres 17 and later. Writes to the
child tables maintain one more index each. The baseline still counts 193 id
casts, mostly on small tables (roles, organizations) and in invitations and
data lifecycle exports; lowering it is follow-up work the check keeps visible.
