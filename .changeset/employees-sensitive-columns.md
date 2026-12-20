---
"better-supabase": minor
---

Employees: the new `sensitiveColumns` option lists columns of the employees table, such as `offboardReason`, that `get`, `page`, `create` and `update` leave out of an employee for callers without `employees.read_sensitive`. It lists none by default, so every payload stays as it was until you name one.
