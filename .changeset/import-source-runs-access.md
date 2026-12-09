---
"better-supabase": patch
---

`list_import_source_runs` now needs the permission that lists a tenant's import runs (`imports.manage`), as `list_import_runs` does. Before, any signed-in user could list the run ids, sources and statuses of any organization.
