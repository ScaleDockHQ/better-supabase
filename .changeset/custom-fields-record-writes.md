---
"better-supabase": patch
---

Custom field writes on a record type that declares no `fields` permission now check its `write` permission through `can_subject`, so a field on a record never takes less than a change to the record. Saving a sensitive field definition with `sensitive` off now needs the field's sensitive permission (`custom_fields.read_sensitive` when it names none), so a caller who only manages fields can no longer open a sensitive field to every reader.
