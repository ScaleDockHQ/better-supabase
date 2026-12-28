---
"better-supabase": patch
---

A token whose `kid` is missing from `SUPABASE_JWKS` is now checked against the JWKS URL (`SUPABASE_JWKS_URL`, else the project's well-known URL), with the same cache and 30 second refetch cooldown as a server without inline keys. Before, a signing key rotation failed every token signed with the new key until the variable was refilled.

Tokens whose `kid` the variable holds still verify without a fetch. When the URL can't be reached, the inline keys decide as before. Keys passed as `auth.jwks` are never looked up anywhere else, so pass them there for a server that must not fetch. `verifierFingerprint` now includes that URL.

`toServerEnv` still passes the inline keys to `@supabase/server` as they are, so `withSupabase({ env: toServerEnv(env) })` verifies with those alone.
