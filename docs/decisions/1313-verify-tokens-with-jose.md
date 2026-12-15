# 1313: Verify user access tokens with jose and keep the imported keys

- Status: superseded by 1314
- Date: 2026-12-08
- Summary: (superseded by 1314) Verify user access tokens with jose and keep the imported keys per fetched key set
- Supersedes: the "key import stays with `@supabase/server`" part of 1247

## Context

`resolveAuth` verified every user access token through `verifyCredentials`
from `@supabase/server/core`. The key set comes from `sharedJwks`
(`src/core/jwks-cache.ts`), which keeps it per process, shares it through
`jwksStore` and fetches it with the app's `fetch`, and it reaches
`@supabase/server` inline. `@supabase/server` 1.10 then calls jose's
`createLocalJWKSet` on every call, so each verification imports the signing
key again (supabase/server#199). Passing the URL instead would keep jose's
remote key set, but `@supabase/server` holds one resolver per process, with no
custom `fetch` and no shared store (supabase/server#198), so that would drop
the cross-instance store and the 600 second ceiling on a Supabase key set.

ADR 1247 measured 72 microseconds through `verifyCredentials` against 50 with
a kept jose key set and kept the import with `@supabase/server`. It rejected
holding a jose key set in better-supabase because that would duplicate the
claim and audience checks, and because the architecture rule allowed only
Supabase packages as runtime dependencies. The owner has since accepted `jose`
as a dependency for token verification. `@supabase/server` already depends on
jose (`^6.2.0`), so the library is on every server that verifies a token
today, and the checks do not need to be written again: they are `jwtVerify`'s
own options.

Measured on this branch against main (`tests/bench/token-verify.ts`, an ES256
key, median of 5,000 calls after 1,000 warm-up calls, the median of 7 to 9
alternating rounds per side, on a loaded Apple Silicon machine):

| Runtime                          | Verification before | after   | Request, memo miss, before | after   | Request, memo hit, before | after  |
| -------------------------------- | ------------------- | ------- | -------------------------- | ------- | ------------------------- | ------ |
| Node 26.13.1                     | 70.3 µs             | 51.1 µs | 75.0 µs                    | 53.8 µs | 1.7 µs                    | 1.7 µs |
| Next.js 16.5 edge runtime (Node) | 100.7 µs            | 66.2 µs | 106.5 µs                   | 73.2 µs | 2.9 µs                    | 2.9 µs |
| Bun 1.3.9                        | 46.5 µs             | 38.4 µs | 52.6 µs                    | 45.7 µs | 1.5 µs                    | 1.4 µs |

"Before" for a verification is `verifyCredentials` run in the same process;
"before" for a request is `resolveAuth` on main. A memo hit does not verify, so
it does not change.

## Decision

`src/auth/verify-token.ts` verifies user tokens with jose's public API:
`decodeProtectedHeader`, `createLocalJWKSet`, `importJWK` and `jwtVerify`. It
keeps one `createLocalJWKSet` per key set object in a `WeakMap`, and jose keeps
each imported key inside it, so a `kid` is imported once per fetched set.
`sharedJwks` returns the same object until it fetches again, so a refetched
set (a rotation or the end of the cache window) is a new key and its keys are
imported again; a set whose `keys` array was edited in place is rebuilt too.
An HS256 key from the set is imported once per JWK as a `CryptoKey`.

It accepts and rejects exactly what `verifyCredentials` accepts and rejects in
`user` mode: a header without `alg` or `kid` fails, an HS256 token needs a key
in the set that names `alg: HS256`, `jwtVerify` checks `exp`, `nbf`, `aud` and
`iss` with no clock tolerance and no algorithm list (the key type decides, as
upstream), and a payload without a string `sub` fails. Failures carry the same
codes (`INVALID_JWT`, and `JWKS_FETCH_FAILED` for a key set jose cannot use),
and a success carries the same `JWTClaims` and `UserClaims` objects.
`tests/auth/verify-token.test.ts` runs a corpus of 47 tokens and key sets
through both paths and requires identical outcomes. The unknown `kid` cooldown
stays in `sharedJwks` (one refetch per 30 seconds), which is the negative
cache.

`resolveAuth` uses it for a non-empty token that is not an API key, in `user`
mode, with a project URL. Everything else (API keys, a missing token, a
missing URL) still goes through `verifyCredentials`, and `@supabase/server`
keeps the clients, env resolution, auth modes and types. The legacy
`jwtSecret` path (`src/auth/hs256.ts`) is unchanged.

`jose` is a direct dependency in `catalog:deps` with `^6.2.0`, the range
`@supabase/server` 1.10 declares. A direct dependency rather than a peer,
because apps never import jose for better-supabase and a peer would make every
app add it; the shared range means pnpm, npm and Yarn resolve one copy (the
lockfile resolves both to 6.2.18 with no new package). The architecture rule
names jose as the one runtime dependency outside the Supabase packages.

This is a workaround for supabase/server#198 and #199. When `verifyCredentials`
takes a resolver or keeps a key set per URL with a custom `fetch`, return to
it and delete `verify-token.ts`.

## Alternatives considered

- Keep `verifyCredentials` (ADR 1247). It costs 19 to 34 microseconds more per
  memo miss on Node and the edge runtime, 8 on Bun.
- Pass the JWKS URL to `verifyCredentials` when no `jwksStore` or custom
  `fetch` is set, so its cached remote key set keeps the keys. It splits the
  behavior by option, drops the 600 second ceiling on a Supabase key set that
  `sharedJwks` enforces, and keeps one resolver per process for a server with
  two projects.
- `createRemoteJWKSet` from jose. It has its own cache, cooldown and fetch,
  which would duplicate `sharedJwks` and lose `jwksStore`.
- Verify with WebCrypto directly, as before #1267. It repeats jose's header,
  key and claim checks and was removed for that reason.

## Consequences

A memo miss is 20 to 30 percent cheaper on Node and the edge runtime. jose
becomes a declared dependency, so an app that drops `@supabase/server` still
has it. The proxy's own-code closure grows by 3.6 KB gzip (`./next/proxy` in
`tests/bundle/baseline.json`), and the Next.js example's server routes by 2.0
to 3.7 KB raw; `./client` and `./react` do not import jose. Error messages for
a rejected token are better-supabase's own wording; the codes did not change.
A jose major needs the differential test to pass before the range moves.
Revisit when supabase/server#198 or #199 ships.
