---
"better-supabase": minor
---

The `mfa` block takes `options.policies` and `options.exclude`, like `sessions`: with `policies: true` it writes a restrictive `bsb_mfa_satisfied` policy on every table in your schema files, so a user with a verified second factor reaches those tables only from an `aal2` session, whatever client sends the request. Sealed block tables add the same check to their reveal and find functions. Without the option nothing changes.
