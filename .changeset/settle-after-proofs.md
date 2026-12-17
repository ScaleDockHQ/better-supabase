---
"better-supabase": patch
---

A contract becomes `active` and a care plan records its agreement when the last proof of consent of their signature request comes in. Before, a request that went through `awaiting_verification` sent its contract back to `in_review` and never activated it, and never marked a care plan agreed. `cancel_signature_request`, and with it recalling or terminating a contract, now also works while a request waits for proofs. The last proof that activates a contract has to come from a person or the service role: an agent gets `ACTOR_APPROVAL_FORBIDDEN`. Run `better-supabase upgrade`.

Contracts that went back to `in_review` this way stay there. Send them for signature again, or activate them by hand.
