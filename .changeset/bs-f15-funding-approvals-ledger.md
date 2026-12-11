---
"better-supabase": minor
---

The `funding` block uses the approvals and ledger blocks when they are installed. A claim waits for an approved `funding_claim` `send` request before it is sent: `requestClaimApproval` files it, `send` checks it before the channel is called and `markSent` fails with `FUNDING_CLAIM_APPROVAL_REQUIRED` until it is approved. The claims table gets an optional `approval_id` column, and `claim` returns `approvalRequired` and `approvalStatus`. With the ledger block, `recordResponse` posts the accepted lines of a claim once, debiting an account per award and crediting `funding:billed:<currency>`. Upgrade note: an app that has the approvals block now has to request and approve each claim before it sends it, and `upgrade` adds the column.
