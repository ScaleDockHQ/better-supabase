---
"better-supabase": patch
---

The `asset_custody` and `asset_holds` tables, which the `assets` block adds with `options.custody` and `options.holds`, now have row level security and no grants for the API roles. They had neither. With `blocks.schema` set to `public`, Supabase's default grants let `anon` and `authenticated` read and write the custody history and holds of every tenant. Run `better-supabase upgrade` and apply the schema change. The functions that read and write them already checked the tenant and work as before.
