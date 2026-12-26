---
from: "0.122"
to: "0.123"
breaking:
  custom-field-value-write-check: "Custom fields refuse a value write on a record type without a write check."
  subject-export-permission: "`request_subject_export` checks the record type's `export` and `read` permission."
codemods: []
---

# 0.122 to 0.123

## custom-field-value-write-check

`custom_fields.manage` alone no longer writes values; the call fails with
`FIELD_SUBJECT_FORBIDDEN`.

1. Run `better-supabase doctor --only BS742`. It names each record type that
   now refuses values.
2. For each one, add `permissions.write` or `permissions.fields` to its
   `recordTypes` entry, or map it in
   `blocks.custom-fields.options.valueWrite`, such as
   `{ expense: "expense.update" }`. `{ "*": "custom_fields.manage" }` restores
   the old behavior for every type you did not map.
3. Run `better-supabase upgrade` and generate the migration.

## subject-export-permission

Declare `permissions.export` on each record type that belongs to one person:
its owner column, such as `{ export: { owner: "owner_user_id" } }`, or a
`check` function that also lets participants in. The export leaves out
credential-like columns such as `token` and `password`. Then run
`better-supabase upgrade` and generate the migration.
