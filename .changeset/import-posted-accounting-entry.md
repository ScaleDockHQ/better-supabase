---
"better-supabase": patch
---

Re-importing a changed `accounting_entry` whose entry is already posted no longer fails the item with `ACCOUNTING_ENTRY_POSTED` on every run. The entry stays as it is, the item counts as unchanged with the warning `IMPORT_ENTRY_POSTED`, and its import record takes the new content hash, so the next run of the same file passes it silently. A draft entry is still replaced. An import target can do the same for its own rows: a write result with `unchanged: true` counts the item as unchanged and still stores the new hash.
