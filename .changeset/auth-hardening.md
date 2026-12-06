---
"better-supabase": minor
---

`better-supabase doctor` warns with BS431 when a hosted project named in your env files still signs access tokens with the legacy HS256 secret. Such tokens can't be verified against the project's JWKS, and supabase-js `getClaims()` then calls Auth's `/user` endpoint for every token. Create an asymmetric signing key in the dashboard and rotate to it to clear the warning. Supabase Lite projects are skipped. The MCP guide now explains that Supabase Auth limits OAuth client tokens to its OAuth endpoints and `GET /user`, and how `offline_access` works.
