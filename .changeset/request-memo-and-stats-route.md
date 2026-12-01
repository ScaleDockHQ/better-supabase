---
"better-supabase": minor
---

`bsb.context()`, `bsb.claims()` and `bsb.getClaims()` now share one token verification and one client per request inside a Server Action body and a route handler, where React `cache()` memoizes nothing; before, each call built its context again. A `createProxy()` without its own `debug.route` now links `x-bsb-stats` to the `debug.route` of the `createNext()` in the same process instead of `/api/bsb-stats`, and warns once in development when the two differ. `bsb.durableCached()` functions gain `served(...args)`, which resolves to `{ value, stale }` so an app can tell a value served from a stale entry while its refresh runs.

The `sessions` module's `better_supabase.session_active()` keeps its answer for the rest of the transaction, keyed on the token's session and user ids, so the restrictive `bsb_session_active` policy looks the session up once per request instead of once per statement; a SQL function that runs many statements over protected tables no longer repeats the `auth.sessions` lookup. Run `better-supabase upgrade` and generate a migration to pick it up.
