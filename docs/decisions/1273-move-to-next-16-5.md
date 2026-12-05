# 1273: Move to Next.js 16.5.0 and test the newest release nightly

- Status: accepted
- Date: 2026-12-05

## Context

`next`, `@next/env` and `@next/playwright` 16.5.0 were published on
2026-12-02 and pass `minimumReleaseAge`. The catalog pinned 16.4.6, and the
example's README said it stayed there. Four things depended on the release:

- `better-supabase/next` imports `redirect`, `forbidden`, `unauthorized` and
  `notFound` from `next/dist/client/components/*.js` and
  `workUnitAsyncStorage` from
  `next/dist/server/app-render/work-unit-async-storage.external.js`.
  `docs/agents/nextjs.md` says to re-check them on each bump.
- 16.5 turns `durableUseCacheEntries` on by default and drops durability from
  a cached function whose modules read `process.env` by a computed name
  (vercel/next.js#102094). The docs cited a run on 16.5.0-rc.1.
- 16.5 writes `page_client-reference-manifest.js` as a program that builds the
  manifest from a table of chunk paths, where 16.4 wrote one JSON literal.
  `tests/next-build` read the literal with a regular expression.
- Next's own runtime is part of every First Load JS and server bundle that
  `tests/next-build` holds to a baseline.

## Decision

Pin 16.5.0 in the default catalog. The peer range stays `>=16.4.6 <17`.

The private imports stay. With the control-flow functions imported from
`next/navigation.js`, `next build` of the example on 16.5.0 fails every route
handler that imports `better-supabase/next` with `MODULE_UNPARSABLE` on
`next/dist/server/route-modules/app-route/vendored/contexts/app-router-context.js`,
as on 16.4.6. `workUnitAsyncStorage` has no public form: nothing public
answers one object per request outside a render. The example's cache handlers
did have one, so they take `CacheHandler` and `CacheEntry` from `next/cache`.
The type test for `onRequestError` keeps its deep import, because importing a
type from `next` loads Next's global `ProcessEnv`, which makes `NODE_ENV`
required in the library's own program.

`.github/workflows/next-latest.yml` runs every night: `scripts/next-latest.ts`
moves the three catalog pins to the newest stable release that is older than
`minimumReleaseAge`, then the job builds the example and runs the library's
`tests/next` and `tests/react`, the `next-config` tests and the example's unit
tests. It leaves `tests/next-build` out, because those baselines belong to the
pinned release.

`tests/next-build` runs each client reference manifest in an empty `node:vm`
context and reads `__RSC_MANIFEST` from it, which reads both forms.

`tests/next-durable-cache` describes 16.5.0. The probe route gains a read with
a literal env read and one with a computed env read, the test reads the new
manifest shape (a worker names a key into the action's `durability` record),
and each row says whether another process filled the entry:

| Scenario                                     | `bsb.public()` | `bsb.remote()` | `bsb.durableCached()` | Literal env | Computed env |
| -------------------------------------------- | -------------- | -------------- | --------------------- | ----------- | ------------ |
| Rebuild, no change                           | no             | no             | yes                   | yes         | no           |
| Migration and `gen`                          | no             | no             | no                    | yes         | no           |
| better-supabase code change                  | no             | no             | yes                   | yes         | no           |
| Restart, the env var the probes read changed | yes            | yes            | yes                   | no          | yes          |
| Restart, per-deployment Vercel vars changed  | yes            | yes            | yes                   | yes         | yes          |

Durability is decided per cached function from the modules it reaches. In one
build with five probes on the probe route, a function with no env read, one
that reads `process.env["NAME"]` and one that destructures `process.env` had
durability, and one that reads `process.env[name]` and one that imports only
`createContextClient` from `@supabase/server/core` had none. So a static env
path in better-supabase cannot make `bsb.public()` durable while
`@supabase/server` reads its env by a computed name (supabase/server#229), and
none is built. BS646 keeps skipping 16.5.

The baselines move to the values measured on this branch, and no slack
changes. The committed numbers are the before values.

| Guard                          | Numbers past the slack | Growth                               |
| ------------------------------ | ---------------------- | ------------------------------------ |
| First Load JS, raw             | 22                     | +280 to +2,072 B (median +747)       |
| First Load JS, gzip            | 187                    | +877 to +3,586 B (median +1,881)     |
| First Load JS, brotli          | 24                     | +557 to +2,335 B (median +1,094)     |
| Server chunks, raw             | 417 of 424 routes      | +558 to +15,448 B (median +9,615)    |
| `en/login.rsc`, raw            | 1                      | 16,816 to 17,006 B                   |
| Proxy bundle ceiling           | 1                      | 718,698 to 720,345 B, ceiling 725 KB |
| `./react (react-server)`, gzip | 1                      | 97,048 to 102,309 B                  |

Raw First Load JS fell on 272 of 296 routes (median 1,691 B less), so those
numbers stay. Of the gzip growth, a build with only the Next.js bump measured
about 1,500 B per route, and the client idempotency keys of ADR 1274 add about
380 B to routes that load the React bindings. `./react (react-server)` measured
101,234 B on `main` before this branch, inside the 5 percent room around
97,048; the 1,075 B of ADR 1274 and ADR 1275 take it past that room.

## Alternatives considered

Stay on 16.4.6 until supabase/server#229 lands. The example would keep
describing a release users have left, and the durable entry behavior on 16.5
would stay measured on a release candidate.

Replace the private imports with `next/navigation`. The build fails, as
above.

Add a static env entry to better-supabase now. It would not change the result,
because `@supabase/server` alone drops durability.

## Consequences

A Next.js release that breaks the private imports or the example fails the
nightly job within a day of passing the release age. A red nightly run opens
no gate on a pull request.

Shared `"use cache: remote"` entries end with each deploy on 16.5. Revisit when
supabase/server#229 is fixed: make the library's env reads static, expect
`tests/next-durable-cache` to change its `bsb.public()` column, and turn BS646
back on for 16.5.
