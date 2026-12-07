---
"better-supabase": patch
---

The Postgres Astro cache client no longer starts a token refresh timer, and reads skip postgrest-js's per-character cleaning of the generated select list, which cost about 140 microseconds for a 200-column list.
