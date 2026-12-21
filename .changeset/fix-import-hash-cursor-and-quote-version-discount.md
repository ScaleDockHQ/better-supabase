---
"better-supabase": patch
---

`export_import_hashes_page` in the `imports` block now accepts an optional `p_after_role` cursor parameter so multi-role pagination (`p_role is null`) compares all four ordering columns `(entity, scope, external_key, role)` and does not drop trailing roles across page boundaries.

`send_quote` in the `quotes` block now copies `discountAmount` from `quote_lines` into `quote_version_lines` when `versionLines` is enabled and both tables declare `discountAmount`.
