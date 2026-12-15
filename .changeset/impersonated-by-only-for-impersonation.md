---
"better-supabase": patch
---

The audit log no longer records an agent or an OAuth client as the impersonator.

`audit_event` and the actor triggers fill `impersonated_by`, the reason and the support session only when `act.kind` is `support` or `impersonation`. An agent or OAuth client is stored as the actor, in the event's metadata, and an `act` claim without a kind has actor kind `oauth-client` instead of `impersonation`. Rows written before the upgrade keep their values.
