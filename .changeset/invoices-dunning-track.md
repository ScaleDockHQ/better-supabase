---
"better-supabase": minor
---

The invoices block adds dunning tracks. `defineDunningTrack` gives each reminder step a channel (email, SMS, letter, registered email or voice), a payment term, a tone and a locale, with a minimum interval between reminders, and `nextDunningStep` decides what one invoice gets on a day, honoring customer exclusion, pause reason codes with a resume date, the 14-day letter and WIK collection costs. `dunningLevelsOf` and `dunningTrackFromLevels` convert to and from the existing dunning levels.
