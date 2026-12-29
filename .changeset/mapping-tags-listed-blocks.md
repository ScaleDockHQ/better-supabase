---
"better-supabase": patch
---

`@bsb block-table` and `@bsb column` tags apply to blocks the config lists by name, such as `blocks: ["memberships"]`. The generated SQL and doctor ignored them for that form unless `sql` set a default such as `sql.schema`, so the block created and used its own table instead of the tagged one.

If you list a block by name and tag a table for it, the next `better-supabase upgrade` rewrites that block's SQL to use your table. Before you apply the migration, check whether the block's own table holds rows and move them to the tagged table.
