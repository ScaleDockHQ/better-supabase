---
"better-supabase": minor
---

`periods` has a `closing` status. In a closing period only a holder of the new `periods.post_closing` permission passes `period_is_open`, and `lock_period` then stops them too. `startClosing` moves one open period to closing, `startEndedClosing` moves every period that has ended, and both emit `period.close_started`.
