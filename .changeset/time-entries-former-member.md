---
"better-supabase": patch
---

`stop_timer`, `running_timer`, `running_timers` and the owner's path of `withdraw_timesheet` now check the time-entries `track` permission, as starting a timer and submitting a week do, so a member who left the organization no longer stops a timer, reads their running timers or withdraws a submitted week there.
