---
"better-supabase": patch
---

Rendering a module with the module render cache records what it reads with less work, so `gen`, `upgrade` and the doctor's BS427 probe take less time on projects with many blocks. The rendered SQL, and which modules a config or schema change renders again, stay the same.
