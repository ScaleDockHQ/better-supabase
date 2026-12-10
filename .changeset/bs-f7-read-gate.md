---
"better-supabase": minor
---

Add `blocks.subjects.options.reads.gate`, which refuses plain Data API selects on the tables of record types with `auditReads` and adds `subject_read`, so every read of a care record is logged.
