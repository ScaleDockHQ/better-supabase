---
"better-supabase": patch
---

The generated batch import function's refusal "a batch target returns one result per item" now carries the hint code `IMPORT_ITEM_INVALID`, like the other item errors.
