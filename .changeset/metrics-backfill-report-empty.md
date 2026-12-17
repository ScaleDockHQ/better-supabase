---
"better-supabase": minor
---

Metrics backfill their history: the first scheduled `metrics_rollup()` of a metric with no points rolls up every older row in chunks (`backfillChunk`, default 30 days), `metrics.backfill()` carries on where a call stopped, and `seed_tenant_defaults` and every `better-supabase db seed` that writes to the database backfill the seeded organizations. `metrics.status()` says when a metric's rows are older than its stored points, and a report run says why it is empty: `run.empty` is `no_rows` when the caller sees no row of the entity and `filtered` when the filters excluded every row.

The new `metrics_backfill`, `metric_status` and `metrics_rollup_range` functions and the changed `run_report` need `better-supabase upgrade` and a migration.
