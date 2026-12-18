---
"better-supabase": minor
---

Add chunk-level embedding model tracking, model-filtered vector search, durable metering-only usage leases, and an append-only enum order warning in Doctor:

- `knowledge` (module v10): adds optional `embedding_model` to `knowledge_chunks`, enforces both document and chunk models across search, recall probes and `set_knowledge_embeddings` (rejecting late writes after a model switch), adds service-only `knowledge.countEmbeddedByModel` and `knowledge.invalidateEmbeddings`, and allows mapped tables to opt into `invalidateStatus: "stale"` and `invalidateMetadataFlag`.
- `vector-search` (module v3): adds optional `vectorSearch.<table>.modelColumn` and `db.$search(..., { model })`, requiring a nonblank `model` on vector queries and filtering candidates before ranking.
- `usage` (module v10): adds durable metering-only `usage_leases`, service-only `startLease`, `settleLease` and `sweepExpiredLeases`, and schedules the `sweep_expired_usage_leases` housekeeping job.
- `doctor`: adds BS741 to warn when a declarative `create type ... as enum` under pg-delta inserts labels in the middle or reorders/removes existing labels relative to the database baseline.
