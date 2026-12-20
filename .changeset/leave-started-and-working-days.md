---
"better-supabase": patch
---

Leave: a requester can no longer send approved leave that has started back to approval, so they can't cancel started leave without a manager. `leave_working_days` counts whole weeks at once, so a call with a range of thousands of years returns at once instead of walking every day.
