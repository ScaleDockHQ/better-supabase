---
"better-supabase": minor
---

A finished import run can be reverted.

Turn it on with `blocks.imports.options.revert: true` (or `{ keepFor: "90 days" }`). `imports.runs.revert({ id })` then archives or deletes the rows the run created and gives updated rows their old values back. A row that changed since the import, or that other rows refer to, stays as it is and shows up in `imports.runs.conflicts` with an `IMPORT_REVERT_*` code. It needs `imports.manage`, records `import.reverted` in the audit log and the outbox, and can be called again safely. `ImportRun.revert` shows the state.

The option adds the tables `import_reverts` and `import_changes`, and every import write reads its row twice more. `import_changes` holds old values until `keepFor` has passed (default 30 days). An import target whose subject is no record type can name its `table`. Without the option nothing changes.
