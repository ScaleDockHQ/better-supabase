---
"better-supabase": patch
---

Rendering a module that needs the tables of every installed block builds that set once per render instead of each time the module asks for it, so `gen`, `upgrade` and the doctor's BS427 probe take less time on projects with many blocks. The rendered SQL and the module render cache behave as before.
