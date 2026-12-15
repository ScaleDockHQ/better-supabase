# 1343: List the app's own tables that an upgrade changes

- Status: accepted
- Date: 2026-12-10
- Summary: `upgrade --plan` and the reviewed migration list the app's own tables that each upgrade step changes

## Context

An app that maps a block onto its own tables (`blocks.<name>.tables`, or a table at the block's default name) keeps the table and lets the block add columns, policies and triggers over it. When a module version bumps, `upgrade` writes the module's forward steps into a migration. The roadmap said that steps do not reach these tables, so an adopted inbox `contacts`, sequences `members` or `ai_document_versions` table is copied by hand. Reading the code shows part of that is already true: each step renders through `ctx.table`, which follows the `tables` mapping, so a column or index step alters the mapped table, and a table move guards on the default name existing. What is missing is visibility. A person cannot tell which of their tables a migration changes, and the data steps of the ADR 0131 merges are not written at all for a mapped table.

## Decision

`upgradePlan` adds `adopted` to each step: the entries of `layout.ownTables` that the step SQL names, as `schema.table`, found by `adoptedTablesOf` (`src/sql/upgrade.ts`). `better-supabase upgrade --plan` writes nothing, lists each module behind its version with its steps and the tables of the app's own that each step changes, and ends with the sorted list. The reviewed migration that `upgrade` writes puts `Changes your own table <tables>.` under the heading of each such step, so the migration can be read before it runs. The JSON output carries the same list as `adopted`.

## Alternatives considered

- **Copy rows for every mapped table automatically.** The merges move data between two tables whose columns the app chose; a generic copy would guess the mapping. Each merge needs a data step that reads the `tables` and `columns` config, which is later work.
- **Reuse `--dry-run`.** It prints file diffs and still runs the sync. A plan that is only about steps and tables is shorter and safe to run in CI.
- **Fail `upgrade` when a step touches an own table.** Most such steps are `add column if not exists` and safe; a note in the plan and in the migration is enough.

## Consequences

A reviewer sees which of the app's tables an upgrade changes before it runs. The data steps for adopted merge targets remain open on the roadmap. `adoptedTablesOf` reads names out of SQL text, so a step that builds a table name at run time is not listed.
