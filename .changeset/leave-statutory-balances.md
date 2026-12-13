---
"better-supabase": minor
---

The leave block exports `leaveBalances`, which keeps statutory and extra-statutory leave apart, each with its own expiry (6 months after the year and 5 years by default, both configurable), and uses the earliest-expiring days first. `proRataEntitlement` gives the entitlement for someone who starts or leaves during the year.
