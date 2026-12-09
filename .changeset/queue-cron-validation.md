---
"better-supabase": minor
---

The drain scheduler's `schedule_job` now checks every cron field against its range and syntax with `better_supabase.cron_schedule_valid(schedule)`, the rules `assertCron` applies, and refuses a schedule such as `abc 99 * * *` with the hint `SCHEDULE_INVALID`. Under pg_cron, its "invalid schedule" error carries the same hint. `better-supabase/blocks/queue` exports `isCron(expression)`, a boolean form of `assertCron`, and `assertCron` now refuses a zero interval such as `0 seconds`, as `nextCronRun` does.
