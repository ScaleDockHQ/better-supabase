---
"better-supabase": minor
---

A table comment can attach a block to its record type with `@bsb on=<block>`, such as `on=attachments bucket=receipts cascade permissions.read=expenses.read`, in place of a `blocks.<block>.on.<type>` entry; a config entry still wins, and doctor BS703 reports a tag that cannot take effect. This also fixes `block-table` and `column` mapping tags reaching only the mapped block: approvals, search and the other blocks that reach a block's table through the record types now render the mapped table, as they do with a config entry. Run `better-supabase upgrade` if you map tables with tags.

`better-supabase/config` also exports `withBlockSubjects` and the `InstanceOn` type, which the CLI now reads through that entry.
