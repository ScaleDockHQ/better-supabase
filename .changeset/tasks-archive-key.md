---
"better-supabase": minor
---

Tasks: the new `permissions.archive` key gates `archive_task` and `archive_tasks`, for archiving and restoring. Without it they keep checking the write key and write shares, as before; name a stricter key, such as your delete key, to keep members who only edit tasks from archiving them.
