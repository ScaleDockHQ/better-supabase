---
"better-supabase": patch
---

User access tokens now verify with `jose` directly, with each signing key imported once per fetched key set instead of once per token. A verification on a session memo miss drops from 70 to 51 microseconds on Node 26 and from 101 to 66 in the Next.js edge runtime; a memo hit is unchanged. Tokens are accepted and rejected exactly as before, with the same error codes (`INVALID_JWT`, `JWKS_FETCH_FAILED`) and claims, and `jwksStore`, a custom `fetch`, key rotation and `purgeKeys` work as before. The wording of the error message for a rejected token changed. `jose` is now a direct dependency with the range `^6.2.0`, the same range `@supabase/server` declares, so an app still installs one copy. API keys and the legacy `jwtSecret` path are unchanged.
