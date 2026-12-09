---
"better-supabase": patch
---

`upgrade` and `doctor` render each configured block's body once per command for the adoption check instead of once for every layout they build, and on a cold cache render only the default SQL of the blocks that can write into a configured block's tables. A warm `upgrade --check` of a 33-block project went from 1.65 s to 1.24 s, a cold one from 3.35 s to 3.08 s, and the output is unchanged.
