---
"better-supabase": minor
---

`bsb.route(options, handler)` takes `input` (Standard Schema validators for `params`, `query` and `body`), a `services` factory built per request, a `problem` mapper from domain errors to Problem Details and a success `status`. The handler gets the validated input and services first, and a better-result `Ok` answers with its value. The handler-first form works as before.

`bsb.action` takes `permissionFor(input, { tenant, bound, ctx })`, which picks the permission to check from the validated input; a resolver that fails refuses the call with `PERMISSION_UNRESOLVED`. `cacheIdempotency({ store })` from `better-supabase/server` claims action submit keys in a durable cache store, such as the Vercel Runtime Cache, instead of the idempotency block's table, and can wait for a submit that is still running.
