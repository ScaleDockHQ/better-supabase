---
"better-supabase": patch
---

A vector search no longer misses the rows of a small tenant in a large table. `knowledge_search`, `memory_search`, `recall_ai_messages` and `search_<table>` read an index over every tenant's rows, and a scan that gave up early returned too few rows, or none. They now compare every row when the caller can read up to 10,000, and when the index returns too few. Put an index on the column that the policy of a `vectorSearch` table filters on, because the search counts the readable rows first. `memory` goes to version 7, `knowledge` to 9 and `vector-search` to 2: run `better-supabase upgrade` and create a migration.
