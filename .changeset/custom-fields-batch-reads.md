---
"better-supabase": minor
---

`better-supabase/blocks/custom-fields` adds batched reads across up to 200 distinct records of one type through `get_field_values_for_subjects(tenant, subject_type, subject_ids[, legal_entity])` (module version 6) and the typed client methods `readValuesFor` and `readFieldsFor` (`BatchFieldValue`, `NormalizedFieldValue`, `InlineFieldValue`). Normalized batch rows include definition metadata in rank then key order and always exclude sensitive and encrypted fields without decrypting; inline rows keep `{ id, text }`, and keyed rows reuse `FieldValue`.
