# 1391: Budget projects in a block of their own and read actuals from time and invoices

- Status: accepted
- Date: 2026-12-11
- Summary: Project budgets live in their own block and read actuals from time entries, the rate card and invoices

## Context

The tasks projects table holds one budget amount and currency, and
`billable-time` holds the rate card, billed time and invoice charges.
Nothing ties a budget to hours, to task or person lines or to the margin a
project earns (BS-N9). Odoo and Harvest show hours and cost against budget,
warn near the limit and report unbilled time by age.

## Decision

- A `project-budgets` block adds `project_budgets` (one row per project) and
  `project_budget_lines`. It requires `tasks`, `time-entries` and
  `billable-time` and changes none of them.
- Actuals are computed on read, not stored: finished time on the project and
  its work items, the rate card's cost, and the `billed` rows of
  `billable-time`. Money stays per currency, and time costed in another
  currency than the budget's is reported in hours, not converted.
- Each budget has a mode: `ignore`, `warn` or `stop`. `check_project_budget`
  adds the work to come to the figures and raises the conflict hint
  `PROJECT_BUDGET_STOPPED` only in `stop` mode. Nothing blocks `log_time`
  itself, because other callers log time without asking first.
- `project_unbilled_ageing` and `project_billing_preview` read, and create
  no invoice.

## Alternatives considered

- Extending the tasks projects table with hours and thresholds. It changes a
  table adopters own and cannot hold lines.
- Stored actuals refreshed by triggers. They drift when a rate or an invoice
  changes, and the read stays cheap with the existing indexes.
- Blocking `log_time` past the stop share. It would make every logger depend
  on the budgets block.

## Consequences

The profitability reads sum time entries for each call, so a project with
very many entries pays for it on every read. Accounting dimension lines that
`billable-time`'s `project_costs` reads are not added, so costs booked
outside the rate card do not show in the margin.

The practices ratchet counts the module's security definer functions, row
triggers and fractional hour columns, so `tests/sql/practices-baseline.json`
gets a `project-budgets` entry of 54, 6 and 4, which includes the modules it
requires.
