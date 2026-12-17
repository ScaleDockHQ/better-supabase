---
"better-supabase": minor
---

The `observations` block can keep raw telemetry from devices.

`blocks.observations.options.telemetry: true` (or `{ keepFor: "6 months" }`) adds `observations.telemetry` with `ingest`, `latest`, `series` and `buckets`. A batch takes a `batchKey`, so a retry answers what the first call answered, and a point is kept once per device, metric and time. Points live in monthly partitions with a BRIN index and their own retention (13 months by default), separate from audit retention, and write no events or audit rows. The latest value per device and metric has its own table.

`createTelemetryHandler` in the `maintenance` block takes `store`, which receives every point and the request's `Idempotency-Key` before the meters are updated.

Without the option nothing changes.
