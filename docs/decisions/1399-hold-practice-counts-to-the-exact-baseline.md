# 1399: Hold practice counts to the exact baseline

- Status: accepted
- Date: 2026-12-15

## Context

ADR 1357 says the counts of the practices test may only go down. The test failed
on a higher count only, so a fix left the old ceiling in place and a later
change could bring the finding back. Rules over the schema files counted each
column twice, once in the `alone` render and once in `with every module`. Two
data conventions had no rule: a creation time on every table, and an index that
starts with the tenant on every tenant table.

## Decision

A count that differs from `practices-baseline.json` fails in both directions. A
lower one asks for `UPDATE_PRACTICES=1`, so the fix and the tighter baseline are
in one commit.

A schema rule counts the variant of a module with the most findings. `with every
module` repeats the columns of `alone` and adds those of an integration, so this
counts each column once and misses none.

Two rules are new. `table-without-created-at` accepts `created_at` or a listed
name for the moment the row was made, such as `occurred_at` or `issued_at`.
`tenant-table-without-tenant-index` reads indexes, unique constraints and primary
keys. Their first counts, 149 and 26, are the tables that exist now.

## Alternatives considered

- **Count the `alone` render only.** Columns that a module adds for an installed
  neighbour would then have no rule.
- **Add `created_at` to every table first.** Many are state tables with one row
  per parent, where the column says nothing. Each is judged when it changes.

## Consequences

A change that lowers a count regenerates the baseline. The counts of the schema
rules are about half of what they were, without any change to the SQL.
