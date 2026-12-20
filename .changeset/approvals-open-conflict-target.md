---
"better-supabase": patch
---

Approvals: `open_approval` names the pending index `(tenant, subject_type, subject_id, action) where status = 'pending'` as its conflict target, so a unique violation on any other index or constraint raises as itself instead of reading as `APPROVAL_PENDING`. In custom mode, where the app's tables may have no such index, it checks for the pending request before the insert.
