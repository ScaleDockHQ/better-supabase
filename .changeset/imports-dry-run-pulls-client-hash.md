---
"better-supabase": minor
---

Four additions for imports that span entities and API sources.

- `imports.chunks.processDryRun(runId)` (`process_import_dry_run`) writes every stored chunk of a dry run in one transaction, in wave order, and rolls it back at the end, so a later entity resolves the rows and foreign keys of an earlier one. Before, each dry-run batch rolled back on its own, and a contact of a customer from the same run failed. It keeps the key map, issues, counts and chunk results. The per-batch dry run is unchanged.
- `imports.options.clientHash: true` stores an item's own `hash` as its content hash, so a source that already hashes its rows skips the unchanged ones. Unset, `hash` is ignored.
- `imports.options.pulls: "cursor"` adds `import_pulls` with the cursor, claim, last success, last error and next due time per tenant and source, readable with the imports manage permission and audited. It also adds the service-role functions `claim_import_pull`, `advance_import_pull` (stores a chunk and moves the cursor in one transaction), `complete_import_pull`, `fail_import_pull`, `due_import_pulls` and `import_hashes` (stored hashes for up to 1,000 keys). Run `better-supabase upgrade`.
- `inventory.options.defaultCountLocation: { code, name }` lets the `stock_count` import create or reactivate that location when the organization has no active location.
