---
"better-supabase": minor
---

The pgtap block adds `tests.set_claims(user_id, claims)` and `tests.set_service_claims(claims)`. They set the same JWT claims as `tests.authenticate_as` and `tests.authenticate_as_service` but keep the current role, so a test that runs as the table owner can call code that reads `auth.uid()` or the claims without writing `set_config('request.jwt.claims', ...)` itself. Run `better-supabase upgrade` to rewrite the helper file.
