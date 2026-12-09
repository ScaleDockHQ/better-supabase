---
"better-supabase": patch
---

Re-importing a changed `accounting_entry` whose entry is already posted no longer fails the item with `ACCOUNTING_ENTRY_POSTED` on every run. The entry stays as it is, the item reports the warning `IMPORT_ENTRY_POSTED`, and the next run of the same file counts it as unchanged. A draft entry is still replaced.
