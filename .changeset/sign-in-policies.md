---
"better-supabase": minor
---

Each organization can require MFA, a passkey or single sign-on of all its members.

Turn on `blocks.mfa.options.signInPolicies`, then use `createMfa` from `better-supabase/blocks/mfa`. `requiredAal: "aal2"` also covers members who never enrolled a factor, and `requireSso` covers members with an address at another domain. `can()` and `tenant_ids_with()` answer no while the session doesn't meet the policy, and `mfa_satisfied(tenant)` and `sign_in_blocked_ids()` are there for your own policies.
