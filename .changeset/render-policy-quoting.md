---
"better-supabase": patch
---

`renderPolicy()` now quotes a policy, schema or role name that is a reserved Postgres keyword, such as `user` or `order`, and keeps the case of a quoted table name instead of lowering it. `readPolicy()` and `getPolicies()` now read a quoted role such as `"Admin"` by its name; before, they returned underscores in its place.
