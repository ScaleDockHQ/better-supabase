---
"better-supabase": minor
---

`approvalWaiter.wait` and `approvalWaiter.wake` take a Standard Schema as `schema`, so a decision that does not pass ends the wait as `invalid` or throws `ApprovalDecisionInvalidError` before the run resumes. `startFor` takes a `mirror` and `registerWorkflowLifecycle` takes `runs`, which copy runs on the Vercel World into the workflows module's `workflow_runs`.
