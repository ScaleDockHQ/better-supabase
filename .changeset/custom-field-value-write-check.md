---
"better-supabase": patch
---

Custom fields refuse a value write on a record the caller can't change. `set_field_value`, `update_field_value` and `delete_field_value` no longer let `custom_fields.manage` alone write values on a record type without a check: a type that registers a `fields` or `write` action keeps its `can_subject` check, a type listed in the new `blocks.custom-fields.options.valueWrite` needs the tenant permission it maps to, and every other type is refused with `FIELD_SUBJECT_FORBIDDEN`.

To migrate, run `better-supabase doctor`: BS742 names each record type that now refuses values. For each one, add `permissions.write` (or `permissions.fields`) to its `recordTypes` entry, or map it in `valueWrite`, for example `valueWrite: { expense: "expense.update", invoice: "invoice.update" }`. `valueWrite: { "*": "custom_fields.manage" }` restores the old behavior for every unmapped type. Then run `better-supabase upgrade` and generate the migration.
