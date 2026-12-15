# 1314: Verify user access tokens through @supabase/server again

- Status: accepted
- Date: 2026-12-08
- Summary: Verify user access tokens through `@supabase/server` again; the speed comes from upstream
- Supersedes: 1313

## Context

ADR 1313 (released in 0.102.0) moved user access token verification out of
`verifyCredentials` from `@supabase/server/core` into `verifyAccessToken`, a
jose verifier in better-supabase that kept the imported keys between calls. It
saved about 20 microseconds per session memo miss on Node. To do that it had to
restate `@supabase/server`'s verification rules in better-supabase: which
header members a token needs, how an HS256 key is picked from the set, which
jose errors mean a broken key set, and the claims it hands back.

The owner rejected that path: "I thought that wasn't using the supabase native
methods? I think that might be a mistake? What if supabase changes their code
or dependencies?" The earlier acceptance of `jose` was about replacing
hand-written WebCrypto, not about replacing Supabase's own verification. A copy
of Supabase's verification rules in better-supabase is not acceptable for a gain
of this size: when `@supabase/server` changes a rule, the copy keeps the old one
without any test noticing.

## Decision

`resolveAuth` verifies a user access token through `verifyCredentials` again,
as before 1313, with the key set from `sharedJwks` passed inline. The comment
on `keysFor` in `src/auth/resolve.ts` names supabase/server#198 and #199 as the
reason the keys are passed inline. `src/auth/verify-token.ts` and its tests are
deleted. `jose` is no longer a dependency of better-supabase or an entry in
`catalog:deps`; nothing else in the library imports it, and it stays installed
as a dependency of `@supabase/server`. The architecture rule and AGENTS.md
invariant 1 say again that the core depends only on `@standard-schema/spec` and
the Supabase packages.

The same tokens are accepted and rejected, with the same codes. Before the
verifier was deleted, the 47-token corpus of 1313 ran once through the reverted
`resolveAuth` against `verifyAccessToken` and every outcome, claims and user
included, matched. Only the message of a rejected token changes back to
`@supabase/server`'s wording.

The speed is to come from upstream: supabase/server#198 (one resolver per URL,
with a custom fetch and a shared store), supabase/server#199 (an inline key
set is imported again on every verification), and the open pull requests
supabase/server#244 (a caller-owned key resolver as the JWKS source) and
supabase/supabase-js#3016 (reuse the imported key in `getClaims()`).
`bench:token` (`tests/bench/token-verify.ts`) now measures only the upstream
path, so the gain shows when those land.

## Cost

Measured on this branch against main at b09ea9f444 (0.102.0, the jose path):
`bench:token`, an ES256 key, median of 5,000 calls after 1,000 warm-up calls,
the median of 7 to 11 alternating rounds per side, on a loaded Apple Silicon
machine.

| Runtime                          | Request, memo miss, jose (0.102.0) | after this change | Request, memo hit |
| -------------------------------- | ---------------------------------- | ----------------- | ----------------- |
| Node 26.13.1                     | 51.8 µs                            | 73.7 µs           | 1.8 µs, unchanged |
| Next.js 16.5 edge runtime (Node) | 71.5 µs                            | 105.8 µs          | 3.4 µs, unchanged |
| Bun 1.3.9                        | 42.7 µs                            | 48.1 µs           | 1.5 µs, unchanged |

A memo miss costs 22 µs more on Node, 34 µs more in the edge runtime and 5 µs
more on Bun, the same numbers 1313 recorded in the other direction. A memo hit
does not verify and does not change.

## Alternatives considered

- Keep 1313. It is faster per memo miss, but it restates Supabase's
  verification rules, and the owner does not accept that copy for this gain.
- Pass the JWKS URL to `verifyCredentials` when no `jwksStore` or custom
  `fetch` is set. `@supabase/server` keeps only one resolver per process with
  no custom fetch, so it splits behavior by option and drops the 600 second
  ceiling `sharedJwks` keeps on a Supabase key set (1313 rejected it too).

## Consequences

Verification follows `@supabase/server` again, including changes it makes to
its rules or its jose range. A memo miss is slower by the amounts above until
upstream ships a resolver or a kept key set. Revisit when supabase/server#198,
#199 or #244, or supabase/supabase-js#3016, lands: re-run `bench:token`, and
pass the URL or the resolver if the upstream change allows it.
