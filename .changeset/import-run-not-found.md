---
"better-supabase": patch
---

The imports functions that load a run by id (`get_import_run`, `cancel_import_run`, `list_import_issues`, `list_import_conflicts` and `list_import_diff`) now answer a caller outside the run's organization with `IMPORT_NOT_FOUND`, the same answer as for a run that does not exist, so no call tells a caller that another organization's run exists. A member of the run's organization without `imports.manage` still gets `IMPORT_FORBIDDEN`. Before, these callers got `IMPORT_FORBIDDEN`, and `list_import_diff` checked no permission at all, so any signed-in user could read any run's counts and diff. A caller that matched `IMPORT_FORBIDDEN` for another organization's run now gets `IMPORT_NOT_FOUND`.
