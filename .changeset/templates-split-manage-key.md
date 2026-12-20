---
"better-supabase": minor
---

Templates: `blocks.templates.permissions` takes `create`, `update` and `delete` keys, as the tags block does. `create` checks creating, forking and unpacking a template, `update` checks renaming, drafts, packing, publishing, the default flag and workflows, and `delete` checks removing one. Each falls back to the `manage` key, so a config that names none of them behaves as before.
