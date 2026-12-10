---
"better-supabase": minor
---

The `approvals` block can test its policies and send an overdue digest. `approvals.policyTest` dry-runs the policies of a subject type and action over amount-band probes and lists steps nobody can decide, approvers who are not members or cannot read approvals, a higher band that needs fewer steps, and delegation loops. `approval_overdue_digest` lists each overdue request once per approver, and `send_approval_digest` notifies them daily as a housekeeping job.
