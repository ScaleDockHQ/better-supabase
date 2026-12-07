---
"better-supabase": minor
---

A job handler can now say how a job ended. `skipJob(reason)` from `better-supabase/blocks/queue` completes the job as skipped: `get` shows `outcome: "skipped"` and `skipReason`, and `drain` and the drain route count it in `succeeded` and in the new `skipped`. A thrown `PermanentJobError`, or any error with `retry: false`, moves the job to the dead letters on that attempt: `listDead` returns it with the new `reason: "permanent"` (`"attempts"` otherwise), `withDeadLetters` hands it to its sink, and the Vercel Queues route acknowledges it. `jobs.fail` takes `retry: false`, `QueueProvider.complete` takes an optional outcome and `fail` an optional `permanent` flag, and `testQueueProvider` checks both. The SQL functions `complete_job` and `fail_job` gain `outcome`, `note` and `permanent` arguments with defaults, replacing the old signatures. Run `better-supabase upgrade` and generate a migration.
