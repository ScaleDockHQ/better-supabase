---
"better-supabase": minor
---

`db diff` can leave schemas and pgmq queues that your schema files do not own out of its plan, so a schema a sync engine creates at runtime or queues made with `pgmq.create` are no longer planned as drops.

- Name them in `database.sql.assumed`, for example `assumed: { schemas: ["stripe"], queues: ["stripe_*"] }`. Schema names are exact; a queue name may use `*`.
- pg-delta leaves every object in those schemas, the schemas themselves, their grants and comments, and the matching queues out of the plan. Your schema files may still reference them, for example with a view or a foreign key on a table in an assumed schema.
- The scope is part of the plan cache key, so changing it plans again. The cache still fingerprints the whole database, so a change inside an assumed schema plans again too, and the new plan still leaves it alone.
