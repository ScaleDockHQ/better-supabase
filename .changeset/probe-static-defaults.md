---
"better-supabase": minor
---

The doctor's BS427 render probe now decides an option or a permission key by the fallback each module reads it with: an entry that differs from that fallback is no longer reported, even when a render without it would give the same files today, and the entries equal to it are confirmed with one render instead of one each. The probe also no longer tries the keys of record types a block registers, which no config file writes. A finding from the probe now says the entry can be removed together with the other entries the probe reports, and BS252 counts the entries the fallbacks decided. On large projects the probe decides far more entries within `tooling.doctor.probeBudgetMs`.
