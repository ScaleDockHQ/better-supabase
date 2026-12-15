# 1301: Policies test set membership with `= any(array(select ...))`

- Status: accepted
- Date: 2026-12-07
- Summary: Policies test set membership with `= any(array(select ...))` so the tenant index narrows the scan

## Context

Generated policies tested tenant membership with
`organization_id in (select better_supabase.tenant_ids_with('x'))`. Postgres
treats policy expressions as security quals and never pulls a sublink in one up
into a join. The `in (select ...)` form therefore stays a hashed SubPlan that
filters every row the scan reads, and no index on the tenant column can narrow
the scan. `organization_id = any(array(select ...))` runs the helper once as an
InitPlan, and the planner uses the array as an index condition.

On Postgres 17.11 with 500,000 rows over 200 tenants, a count as a member of
one tenant read 24,165 buffers in 35 ms with the first form and 2,518 buffers in
0.8 ms with the second. As a member of no tenant, the first form still scanned
the table in 24 ms and the second took 1.6 ms. Both forms return the same rows:
both are false for an empty set and null for a null column.

The audit log read policy had a second problem. It read
`tenant in (select ...) or (select audit_reads_all())`. An OR arm that no index
can serve turns the whole policy into a filter, so platform staff and tenant
members both scanned the log.

## Decision

`createPolicy` in `src/sql/emit/policy.ts` rewrites every
`col in (select fn(...))` in a `using` or `with check` expression to
`col = any(array(select fn(...)))`, through `indexFriendlyPolicy` in
`src/sql/policy-shape.ts`. The scope helpers in `src/sql/scope.ts` and the tag
statements emit the array form directly. A sub-select with `from`, `where` or a
cast is left as written, because the rewrite would change its meaning.

The audit read policy becomes
`tenant = any(array(select audit_read_tenants())) or (tenant is null and (select audit_reads_all()))`.
`audit_read_tenants()` is security definer and returns the caller's readable
tenants, or every tenant in the log for platform staff, read with a skip scan
over the tenant index. Both arms are indexable, so the planner can use a
BitmapOr.

The array form is fast only with an index that leads with the column. Without
one, Postgres compares every row with each element of the array: on 200,000
rows, 1,000 ids took 427 ms in the array form against 21 ms for the hashed
`in (select ...)`. The two therefore come as a pair. Every table the blocks
generate has an index that leads with its tenant column, and
`tests/sql/policy-index-pairing.test.ts` fails when a generated array-form
policy tests a column no index leads with. Doctor check BS246 reports the
`in (select fn())` form only on a column an index leads with, and BS247 reports
the array form on a column without one, which also covers the policies the
blocks put on the app's own tables. Authorization providers can run the same
checks for their own helpers, and supabase/splinter#226 proposes BS246 as a splinter
lint.

## Alternatives considered

Keeping `in (select ...)` and relying on the planner: it cannot pull the sublink
up in a security qual on any supported Postgres version. A join to a membership
table in the policy: it reads the membership table once per row unless the
planner hoists it, and it repeats the permission logic the helpers own. A
security definer function that returns a boolean per row: it runs once per row
and hides the column from the planner.

## Consequences

Every consumer gets a migration that recreates the tenant policies of its
tables, the tag policies and the audit read policy, with no change in who reads
what. Hand-written policies keep working, and BS246 points at the faster form.
A block policy on an app table whose tenant column has no index is slower than
before for callers with many tenants until the app adds the index BS247 names.

Some plans stay slow in either form. A newest-50 ordered scan for a caller with
no tenant walks the whole `created_at` index, because the planner cannot know the
array is empty before it picks the plan. A gate that is the same for every row,
such as `(select reads_all())`, does not become a one-time filter inside a
policy. Revisit if Postgres learns to pull sublinks up in security quals.
