---
"better-supabase": patch
---

Block functions now filter in forms an index can serve: a nullable tenant matches through `notDistinct`, text ids compare through `try_column_type` instead of casting the id column to text, child tables get indexes that start with the parent column, and `search.watch` triggers match the tenant column. `upgrade` adds the new indexes and replaces the functions; no config change is needed.
