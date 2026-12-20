---
"better-supabase": minor
---

`blocks.approvals.options.serviceFields` lists app columns of `approval_requests` that only the service role sets through `request_approval`'s `fields`, such as the agent run, tool call or workflow a request came from. Another caller passing one gets `APPROVAL_FORBIDDEN`, so a member can no longer write provenance that approvers trust.
