# 1413: An import revert restores recorded rows

- Status: accepted
- Date: 2026-12-16
- Summary: With options.revert on, the block records each row an import writes as it was, and a revert undoes only rows that are still as the import left them

## Context

A wrong mapping or a wrong file shows after the run has finished. Until now
the way back was a database restore or hand-written SQL. Targets write through
their own functions, so the block does not know which tables a write touches.

## Decision

`blocks.imports.options.revert` is off by default, because it stores old
values and reads each row twice more. With it on, the block calls a target and
a stable function that reads the subject's row in one query. A stable function
sees the snapshot from before the write, so the block gets the old row without
asking the target for it, and a missing row means the target created it.

`import_changes` keeps the old values of the changed columns, a hash of the row
after the write and a hash of the rows that cascade from it. A revert compares
both hashes first. It archives a created row when the record type has
`deletedAt` and deletes it otherwise. An update that also changed dependent
rows is a conflict, because putting back half of a document is worse than
leaving it.

A conflict is a row in `import_run_issues`, next to the conflicts of the run,
and never stops the rest. `revert_import_run` works in batches, so a large run
fits in a statement timeout, and it can be called again at any point.

## Alternatives considered

Reading the audit log does not work: it can redact columns, and not every
table is audited. An `undo` function per target asks every app and block to
write one, and it has to be right exactly when the import was wrong already.
Deleting rows by `created_at` also deletes what people added meanwhile.

## Consequences

- A revert does not undo effects of an import such as a message or a movement.
- A target whose subject is no record type names its table, or its changes are
  reported as `IMPORT_REVERT_UNSUPPORTED`.
- `import_changes` can hold personal data for `keepFor`, 30 days by default.
