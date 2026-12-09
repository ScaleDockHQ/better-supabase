---
"better-supabase": patch
---

A provider's `actionKeys.recordTypes` entry now applies to the record types a block registers, such as `calendar_event`.

- A permission key resolves most specific first: the app's config, then the provider's `actionKeys.recordTypes.<type>`, then its `actionKeys.blocks.<block>`, then the block's default. Before, the block's key or default always won over the provider's record type key.
- `config actions` reports the source of each key of a block's record type, instead of `config` for a key the block filled in.
- Breaking only for a provider that already maps a block's record type in `actionKeys.recordTypes` and relied on that entry being ignored: the registry checks (custom fields, subjects, relations, approvals, pipelines) now check that key. Doctor BS251 lists the functions whose key changes before `upgrade` writes them.
