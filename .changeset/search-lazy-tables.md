---
"better-supabase": patch
---

`db.$search()` loads a lazy table and the tables its `select`, `include` and `where` reach before it searches, so a schema with `lazyTables` no longer answers `unknown table` for a table nothing has read yet.
