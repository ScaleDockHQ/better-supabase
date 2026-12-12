---
"better-supabase": minor
---

`data-lifecycle` binds retention to a record type: `options.recordRetention` anonymizes or deletes a tenant's records, such as hiring candidates or contacts people, once their reference date is older than the retention policy for the rule's kind, skips records under a legal hold, a `held` column or a restriction of processing, and writes one `retention_log` evidence row per record. `apply_record_retention(batch)` and `createRetention().applyRecordRetention()` run it from a cron.
