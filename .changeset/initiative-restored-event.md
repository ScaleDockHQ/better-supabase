---
"better-supabase": patch
---

Restoring an initiative in the projects block now records `initiative.restored`, and `initiative.archived` is recorded only when an initiative is archived, not on every call.
