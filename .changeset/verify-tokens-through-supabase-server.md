---
"better-supabase": patch
---

User access tokens verify through `verifyCredentials` from `@supabase/server` again, as before 0.102.0, instead of better-supabase's own `jose` verifier, so verification follows Supabase's own rules. The same tokens are accepted and rejected with the same error codes (`INVALID_JWT`, `JWKS_FETCH_FAILED`) and claims; only the message of a rejected token returns to `@supabase/server`'s wording. `jose` is no longer a direct dependency; it is still installed through `@supabase/server`. A verification on a session memo miss costs about 22 microseconds more on Node again until supabase/server#198 and #199 ship; a memo hit is unchanged.
