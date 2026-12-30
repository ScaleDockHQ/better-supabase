---
"better-supabase": patch
---

`redecide_coverage` and `decide_coverage` in the contracts block have two checks they missed:

- An agent, an OAuth client or a support session acting for a user can't run `redecide_coverage` and gets `ACTOR_APPROVAL_FORBIDDEN`, as in `decide_coverage`. An agent with the user's scopes could change who pays for a decided work line and how much. If an agent does this in your app, let the person run it, or run it on the server with the service role after an approval.
- `decide_coverage` raises `COVERAGE_NOT_FOUND` when `coverage_id` names a coverage of another organization or one that doesn't exist. It stored a coverage of another organization, and failed with a foreign key error for one that doesn't exist.

Both functions are open to signed-in users since 0.131.0. Run `better-supabase upgrade` and generate a migration to get the checks.
