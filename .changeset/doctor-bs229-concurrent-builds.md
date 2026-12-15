---
"better-supabase": patch
---

Doctor's BS229 no longer tells you to move `create index concurrently` into a migration of its own. The Supabase CLI 3.5 runs a concurrent build on its own, outside the migration's transaction, so the finding now asks for `concurrently` in any migration, also one pg-delta wrote. An index inside a migration's own `begin` and `commit` gets its own message: move the build after the `commit`.
