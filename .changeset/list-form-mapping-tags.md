---
"better-supabase": patch
---

`@bsb` table tags that configure a block now work when the config lists every block by name, such as `blocks: ["contacts", "approvals"]`. They were ignored for that form unless `sql` set a default such as `sql.schema`:

- `block-table` and `column`: the block's SQL used its own table, `better_supabase.companies` for example, instead of the tagged app table, and doctor didn't check the tagged table.
- `subject blocks=tags`, `history` and `lifecycle`: the block's `on` didn't get the table's record type, so `field-history` kept no history for a table tagged `history`.

If your config lists its blocks by name and your schema files hold these tags, run `better-supabase upgrade`, then generate a migration and read it before you apply it. With `block-table`, the block's functions and policies move to the tagged table. Rows the block already wrote to its own table are not copied.

A `lifecycle stage=status pipeline=deals` tag now stops `upgrade` with "categories must map each category to open, success or failure", as it already did for blocks written as objects, because the `pipelines` block needs categories and this tag can't hold them. Use `on=pipelines stage=stage_id pipeline=deals categories.open=open categories.won=success` instead.
