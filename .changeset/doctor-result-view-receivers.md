---
"better-supabase": patch
---

`doctor` reads a call through a `withBetterResult` view, or through a function that returns one, as a call on the client it wraps. BS609, BS634 and BS635 report reads such as `rdb.customers.list()` again, under the same baseline target as `db.customers.list()`.
