---
"better-supabase": minor
---

Every migration the CLI writes now starts with `-- @bsb-migration <kind> <version>`, and doctor and the CLI read a migration as the library's only by that line or the header an older release wrote, never by its file name. A migration of your own named like `<stamp>_better_supabase_upgrade.sql` now counts as yours, so BS125 checks the functions it defines and its drops and replacements count as yours. In a project with declarative schema files, BS125 and the app table checks take ownership from those files, and migrations only decide whether a function is still live.
