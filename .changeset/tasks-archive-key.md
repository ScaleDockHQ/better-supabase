---
"better-supabase": minor
---

Tasks: the new `permissions.archive` key gates `archive_task` and `archive_tasks`, for archiving and restoring. Without it they keep checking the write key and write shares, as before; name a stricter key, such as your delete key, to keep members who only edit tasks from archiving them. A trigger checks the same key when a direct update by the API roles changes `archived_at`, so members can't archive, restore or re-date tasks on a table your app owns around those functions; the service role and your own security definer functions are exempt.
