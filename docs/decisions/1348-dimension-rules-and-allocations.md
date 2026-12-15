# 1348: Dimension hierarchies, defaults, rules and allocations live in `accounting`

- Status: accepted
- Date: 2026-12-10
- Summary: Dimension hierarchies, defaults, rules and allocations live in `accounting`, applied when an entry posts

## Context

`accounting_dimensions` and their values were a flat tag list: a line carried
`{ project: "apollo" }` and a report filtered on it. A multi-location or
project-based tenant also needs values that roll up, values a customer or an
account fills in, accounts that require or forbid a dimension, and shared costs
such as rent spread over units. Business Central and Sage Intacct have all of
these.

## Decision

- Dimension values get an optional `parent_value_id` (a self-referencing
  column, never the value itself, and cycle-checked by
  `set_accounting_dimension_value_parent`). A report filter value
  `{ "rollup": "NL" }` expands to `NL` and its descendants through
  `accounting_expand_dimension_filter`; a plain string stays an exact match, so
  no existing call changes.
- Six optional tables (`dimensionDefaults`, `dimensionRules`, `dimensionBlocks`,
  `allocationRules`, `allocationTargets`, `allocationRuns`) carry the rest. They
  are optional like the budget tables, and `tables.<name>: null` removes them.
- `accounting_post` calls `accounting_apply_dimension_rules` before it checks
  dimension values. Defaults fill what a line omits (account and party sources
  by priority, then relationship defaults in one pass), then the required,
  same code and no code rules and the blocked pairs are checked. A line's own
  values are never replaced. System postings (`fx_revaluation`, `fiscal_year`,
  `opening_balance`, `allocation`), reversals, the year-end close and ledger
  imports are exempt, because they cannot supply dimensions (Business Central's
  revaluation has the same limit).
- `run_accounting_allocation(rule, period)` books one balanced entry through
  `upsert_accounting_entry` and `post_accounting_entry`, with the source type
  `allocation`, and records the run in a table with a unique key on rule and
  period. A second call returns the first run. The entry has one credit line
  that takes the cost off the source and one debit line per target.
- Writes go through functions that need `accounting.manage`; running needs
  `accounting.post`, so an approval policy on posting covers it.

## Alternatives considered

- Roll-up on by default for every filter: it would change the result of an
  existing report once an app sets a parent, and a parent can also carry its own
  postings.
- Defaults applied when a line is written: invoices and other blocks write lines
  through their own paths, and posting is the one place all of them pass.
- Financial allocation bases (spread by account balances): the first slice takes
  percentage and statistical weights, which cover rent by area and headcount.

## Consequences

The accounting module gains six tables, one column and thirteen functions, and
its generated SQL, catalog and goldens change. A tenant with no rules or
defaults pays one extra function call per posted entry.
