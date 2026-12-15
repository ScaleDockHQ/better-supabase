---
"better-supabase": minor
---

**Breaking:** functions that sign, confirm, review, pay, post or refund in a person's name refuse agents, OAuth clients and support sessions.

An approval already refused a caller with an `act` claim or a `client_id`. The same check now covers 77 more functions, such as `sign_signature`, `confirm_draft_order`, `post_payment_batch`, `create_refund`, `void_invoice` and `close_fiscal_year`. Such a call fails with code `42501` and hint `ACTOR_APPROVAL_FORBIDDEN`. `record_consent` refuses only a granted consent, `transition_contract` only `activate`, and `run_subscription_billing` only a run that is not pro forma.

A signed-in person and the service role work as before. If an agent called one of these functions, ask the person to do the step, or run it on the server with the service role after an approval. ADR 1395 lists the functions that stay open to agents.

The message of `ACTOR_APPROVAL_FORBIDDEN` is now "Only the user may do this, not an agent or client acting for them".
