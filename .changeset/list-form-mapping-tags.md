---
"better-supabase": patch
---

`@bsb block-table` and `@bsb column` tags now work when the config lists every block by name, such as `blocks: ["contacts", "approvals"]`. The tags were ignored for that form unless `sql` set a default such as `sql.schema`: the block's SQL used its own table, `better_supabase.companies` for example, instead of the tagged app table, and doctor didn't check the tagged table.

If your config lists its blocks by name and your schema files hold these tags, run `better-supabase upgrade`, then generate a migration and read it before you apply it. The block's functions and policies move to the tagged table. Rows the block already wrote to its own table are not copied.
