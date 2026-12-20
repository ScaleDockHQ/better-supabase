---
"better-supabase": patch
---

`db.$table` and `withBetterResult` find a repository without scanning the schema. An existing result view sees tables registered later and no longer reads unused server helpers when you create it.
