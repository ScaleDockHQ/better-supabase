---
"better-supabase": patch
---

`better-supabase gen`, `upgrade` and `doctor` start faster. They rendered and parsed the default SQL of every block on each run, also in an app whose blocks run over none of its own tables. They now read only the blocks that do. On a 150 table schema with two blocks, a `gen` with nothing to change takes 0.7 seconds instead of 2.
