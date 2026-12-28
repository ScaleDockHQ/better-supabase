---
"better-supabase": patch
---

The `asset_custody` and `asset_holds` tables, which the `assets` block adds with `options.custody` and `options.holds`, now have row level security, as every other block table does. The API roles already had no rights on them, because the block revokes the schema's default privileges before it creates its tables. Run `better-supabase upgrade` and apply the schema change.
