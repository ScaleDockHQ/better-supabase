---
"better-supabase": patch
---

The CLI writes generated files in the same order on every machine. It sorted names with the machine's locale, so `gen --check` could report a difference between two computers. The next `gen` may reorder names once, for example `row-scopes.manage` before `row_scopes.manage`. With `gen.permissionCatalog` and such a pair of keys, that run also writes one permission catalog migration that holds the same keys and grants as the last one.
