# 1386: Scope rows by link value inside a tenant

- Status: accepted
- Date: 2026-12-11
- Summary: Row scopes narrow a tenant's rows by link value, owner or linked record with one restrictive policy per record type

## Context

Row level security scopes rows by tenant through the permission check. The next
request after that is per-branch, per-legal-entity and per-team visibility: a
branch manager scoped to Utrecht sees only Utrecht customers, their invoices and
their tasks. Frappe's User Permissions restrict documents by the value of a link
field, and SAP Business One grants access by relationship (owner, team, branch)
with unowned documents left open. bsb had nothing between the tenant and the
record permission.

## Decision

A new `row-scopes` block stores assignments in `row_scopes` (tenant, user, kind,
value, `applies_to`, `is_default`) and compiles the scopes declared in
`blocks["row-scopes"].on.<type>.scopes` into one restrictive policy
`bsb_row_scopes` per record type, for `authenticated`, with the expression as
both `using` and `with check`.

- A `link` scope: a caller with no assignment of the kind in the row's tenant
  sees every row, and one with assignments sees rows whose column holds an
  assigned value. A `owner` scope compares the column with `auth.uid()`. A `via`
  scope shows a row when the record its column points at is visible, so invoices
  follow customers through the customer's own policy.
- The policy calls two security definer helpers in uncorrelated `array(select
  ...)` subqueries, so Postgres evaluates them once per statement and the column
  comparison stays an index condition (ADR 1301).
- A row with no value in the column stays visible unless `nullVisible: false`,
  matching Business One's rule that unowned documents stay open.
- `is_default` assignments fill the column of a new row through a `before insert`
  trigger.
- `assign`, `revoke` and `list` need `row_scopes.manage`, except a caller's own
  list, and record `row_scope.created`, `.updated` and `.deleted` with an audit
  entry in the `access` category.

The block asks the permission check only for `row_scopes.manage`, so it works
with the built-in roles and with an authorization provider.

## Alternatives considered

- One policy per scope kind. Postgres ANDs restrictive policies anyway, but one
  policy per table keeps the catalog small and the order fixed.
- A trigger that filters reads. Triggers can't filter selects.
- Tree scopes (`hide_descendants`). They need to know each link table's parent
  column. Left for a later change; the assignment table is unchanged by it.
- Non-uuid link values. The assignment column is a uuid.

## Consequences

Apps scope customers, invoices, tasks and any record type with a tenant column
without forking a block. Restricted callers pay one more condition per row, and
the scope column wants an index that starts with the tenant. The doctor has no
check for that index yet. We revisit for hierarchies and for `bigint` link keys.
