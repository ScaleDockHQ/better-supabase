---
"better-supabase": minor
---

Approvals are scoped to the organization. A pending request is unique per organization, subject and action (`approval_requests_pending_tenant_idx` replaces `approval_requests_pending_idx`), so a subject id that several organizations share no longer blocks one with another's request, and `is_approved` reads only the requests of the caller's member organizations. An approver decides as an active member of the request's organization: a removed, suspended or disabled member no longer matches a policy's `users`, `role` or `team`, a delegation to them lapses, and a `team` matches only a team of that organization. Set `blocks.approvals.options.externalApprovers` to `true` to keep letting named users and delegates outside the organization decide; a suspended membership still refuses them.
