---
"better-supabase": minor
---

Add `blocks.<name>.subjectColumns`: a block table that links rows to any record through `subject_type` and `subject_id` can now add a typed column per subject type, with a foreign key to the record's table and an index. The database then refuses an id of no row, and deleting the record cascades or is refused. `sameTenant: true` keys the column with the tenant so a row can't point at another tenant's record. The `templates` block's `clone_row` now copies only children that point at the row through a plain single-column key.
