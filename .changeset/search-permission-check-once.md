---
"better-supabase": patch
---

`search`, `search_page`, `search_recents` and `search_favorites` check what the caller may read in one `can_subjects` call per type. Postgres could repeat that call for every match when it joined the result with a nested loop, so a search over a type with a costly policy could take seconds. The results are the same.

Run `better-supabase upgrade`, then generate and apply a migration.
