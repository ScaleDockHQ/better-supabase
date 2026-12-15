---
"better-supabase": minor
---

`verify_api_key` returns the key's `limit` when it answers `rate_limited`, so the 429 for an API key sends `RateLimit-Policy`. Run `better-supabase upgrade` for `api-keys`, and apply the new function. No stored value changes.
