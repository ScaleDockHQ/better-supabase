---
"better-supabase": minor
---

The `otel` plugin follows the OpenTelemetry semantic conventions 1.46 and the GenAI conventions 0.1, now pinned apart as `SPEC_PINS.otelGenAi`. No attribute changes its name. `db.client.operation.duration` gets the recommended buckets 0.0025, 0.025, 0.25 and 2.5, and a batch of one read is described as that read, without `db.operation.batch.size`. The `otlpLogs()` webhook encoder follows OTLP 1.12 and retries a 408.
