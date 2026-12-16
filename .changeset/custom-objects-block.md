---
"better-supabase": minor
---

Add the `custom-objects` block: tenants define their own entity types at runtime with typed fields (text, number, money, dates, selects, relations, users, email and url), and store, list, filter, sort and search their records. Postgres checks every write against the fields, keeps unique and indexed values in side tables, and refuses field changes the stored values do not fit. Records are subjects, `custom_objects.read`, `.write` and `.manage` guard them, and `customObjectSql` exports an object as declarative SQL for a real table.
