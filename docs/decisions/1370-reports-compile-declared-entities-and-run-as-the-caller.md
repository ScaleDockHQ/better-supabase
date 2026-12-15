# 1370: Reports compile declared entities and run as the caller

- Status: accepted
- Date: 2026-12-11
- Summary: Reports compile declared entities to SQL that runs as the caller, with dashboards and exports that run as the requester

## Context

Apps need user-built tables, pivots and dashboards over data that other blocks
and the app already hold, such as invoices, time entries and orders. Odoo and
Metabase give each user a report builder; the hard part is access. A report
runs over rows the author may see, is shared with people who may see fewer
rows, and is exported later by a job that has no user. `saved-views` stores
list filters, `metrics` stores time series per declared metric, and neither
groups by several fields or pivots.

## Decision

A new `reports` block (`src/blocks/reports`, `src/sql/modules/reports.ts`,
`reports-run.ts`, `src/core/report-definition.ts`).

- The app declares entities with `defineReportEntity`: a table, a tenant column,
  the typed columns a report may use, fixed `where` equalities, a time zone and an
  optional extra permission. Nothing else is reachable, and every identifier in
  generated SQL comes from that list and is quoted.
- A report is plain JSON: filter tree (the same tree as the list filters), up to
  four groupings over rows and columns with date buckets, one to eight measures
  (`count`, `count_distinct`, `sum`, `avg`, `min`, `max`, checked against the
  column type), a sort and a limit. TypeScript and SQL refuse the same definitions.
- `compile_report` turns a definition into SQL text and `run_report` runs it as
  `security invoker`, so the row level security of the app's table decides which
  rows every group counts. Totals come from a second ungrouped query, so grouped
  sums match a list of the same rows. Pivoting is done in TypeScript from the
  flat cells.
- Saved reports and dashboards are `private` or shared with the `tenant`. A
  dashboard holds panels over a saved report or an inline definition; a panel the
  caller may not run answers an error and the others still run.
- Exports queue a job on `reports_export`. `run_report_export` is service only: it
  switches to the requester's claims and the `authenticated` role, as `bulk_step`
  does, so an export never holds rows its requester cannot see, and it fails the
  export when the report no longer runs for them. The app's `store` callback saves
  the file and the block keeps the object path.
- Permissions: `reports.read`, `reports.write`, `reports.manage` and
  `reports.export`. Members get read and write, admins all four.
- Hooks, list surfaces and record binding are not added: a report is not a record
  type of its own, and no flow needs a hook before a save.

## Alternatives considered

- Store raw SQL per report. Rejected: it cannot be checked against the declared
  columns, it bypasses the tenant column and it cannot be edited by an assistant.
- Run reports as `security definer` with an explicit tenant filter. Rejected:
  it would ignore per-row policies such as legal entity access, which is the
  requirement.
- Build the pivot in SQL with `crosstab`. Rejected: column sets differ per run, and
  the flat cells are what a chart needs too.
- Build on `metrics`. Rejected: metrics are declared in code per series and
  rolled up on a schedule; a report is data the user defines at run time.

## Consequences

An app gets a report builder by declaring entities and rendering the cells. The
cost is a dynamic SQL compiler to keep safe: its tests cover every operator and
the refusal of unknown columns. A run reads the table directly, so very large
tables need the indexes their policies already want; `maxRows` bounds the result,
not the scan. Revisit if users need joins between entities or stored results.
