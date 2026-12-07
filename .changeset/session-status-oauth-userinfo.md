---
"better-supabase": patch
---

`sessionStatus` checks a token Auth issued to an OAuth client at `GET /auth/v1/oauth/userinfo`, since Auth accepts those tokens at `GET /auth/v1/user` only for now, and asks Auth with a plain `fetch` instead of building a supabase-js client.
