---
"better-supabase": minor
---

The shifts block exports `checkWorkingTime`, which checks a roster against a rule set and returns the violations per shift and per employee with a live count. `DUTCH_WORKING_TIME_RULES` holds the Dutch Working Hours Act: 11 hours rest (once in 7 days 8), 12 hours a shift, 10 a night shift, 60 hours a week, 48 on average over 16 weeks and 36 night shifts in 16 weeks. Rule sets are data, so a collective agreement adds its own rules.
