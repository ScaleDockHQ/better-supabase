---
"better-supabase": patch
---

The actor of a status change (`transition`, and the quotes and invoices functions that take an `actor`) now names who acted only for the service role. For a signed-in caller its `id`, `name` and `email` are dropped and only `ip` and `userAgent` reach the history, so a member can no longer record a change as a customer. Pass a portal visitor's name and email from a server with the service role.
