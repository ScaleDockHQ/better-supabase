---
"better-supabase": minor
---

`better-supabase doctor` has a new rule, BS126: a table in an exposed schema with row level security and a permissive policy that names `anon` or `authenticated`, while that role holds no table or column grant, is reported. Supabase stopped granting new tables in `public` to the API roles by default on 2026-04-28, so such a table answers no Data API request. The generated block SQL already grants every table it exposes, and a test now checks that.
