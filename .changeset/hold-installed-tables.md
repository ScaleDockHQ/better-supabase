---
"better-supabase": patch
---

Rendering the blocks builds the set of every installed block's tables once per layout instead of once for each module that asks for it, so `gen`, `upgrade` and the doctor's BS427 probe spend less time on projects with many blocks. The rendered SQL and the module render cache behave as before.
