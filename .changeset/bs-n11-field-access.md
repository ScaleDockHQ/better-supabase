---
"better-supabase": minor
---

Adds the `field-access` block: name columns of a record type that only callers with a permission may read or write. It renders a masked read view that carries each caller's decisions per field, and a trigger that refuses a write to a guarded column. It works with or without an authorization provider, and a provider's `fieldViews` and `fieldWrites` replace the block's own view and trigger.
