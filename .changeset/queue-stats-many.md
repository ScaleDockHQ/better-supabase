---
"better-supabase": minor
---

`queue` adds `better_supabase.job_queue_stats_many(queues text[])` and optional `QueueProvider.statsMany`. Calling `queue.stats()` for more than one queue reads every queue in one database call and falls back to per-queue `job_queue_stats` when the database has not been synced yet or the API schema does not expose the batched function.
