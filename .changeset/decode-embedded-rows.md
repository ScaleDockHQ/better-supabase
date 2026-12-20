---
"better-supabase": patch
---

`db.$decode(table)` reuses column and relation metadata across calls. With lazy tables, decoding a payload loads only its table and embedded relations, so matching keys inside JSON columns no longer trigger unrelated imports.
