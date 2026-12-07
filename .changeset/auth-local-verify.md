---
"better-supabase": minor
---

Session cookies are decoded with the platform base64 decoder, and access tokens with a `kid` are verified with a public key imported once per key instead of once per request. A token whose `nbf` is up to 60 seconds in the future now verifies, as Supabase's `get_claims` spec allows for clock skew.
