---
"better-supabase": minor
---

New `document-lifecycle` block: submit, cancel and amend any record. Name the record types in `blocks.document-lifecycle.on` (invoices, quotes, timesheets and payroll runs have presets) and the database locks a submitted record, its child rows and its deletion for every role, including the service role. A cancelled record can be amended into a new draft named after it with `-1`, `-2` and so on, linked to the original. The client has `submit`, `cancel`, `amend`, `get` and `list`, and the block records `lifecycle_document.submitted`, `.cancelled` and `.amended` events.
