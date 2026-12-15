---
"better-supabase": patch
---

An audit log on your own table pages by the type of its id column. Entries with the same time and a `bigint` id came back in text order, with 10 before 9, so a page could skip or repeat one.
