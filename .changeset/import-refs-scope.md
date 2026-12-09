---
"better-supabase": patch
---

`import_upsert_batch` resolves an item's `refs` within the item's scope, as `import_resolve` does: the primary record of the same scope first, then of a scope the run's `scopeAliases` lets it read. Before, a key that existed in two scopes resolved to the record of either. A ref that only matched a record in another scope with no alias for it now reports `IMPORT_REF_MISSING` instead of linking across scopes.
