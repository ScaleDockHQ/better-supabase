---
"better-supabase": patch
---

`purge_field_definition` now checks the manage key when `blocks.custom-fields.permissions` names no `purge` key, as documented. With a renamed manage key it checked the unrenamed `custom_fields.manage`, so every caller but the service role was refused.
