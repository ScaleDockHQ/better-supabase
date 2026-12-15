---
"better-supabase": minor
---

A state machine can lock its status column with `lock: { setting }`, so the status changes only inside functions that set a transaction setting and any other change fails with `STATE_LOCKED`. A machine with `cascade: true` also deletes its history, stages and lifecycle rows when the subject row is deleted.
