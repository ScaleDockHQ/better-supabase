---
"better-supabase": minor
---

Passkey sign-in on the server: `startPasskeySignIn` and `finishPasskeySignIn` in `better-supabase/next/sign-in` run Supabase Auth's passkey flow (beta, supabase-js 2.120) from Server Actions and commit the session like `signInWithPassword`, and `createPasskeyController` in `better-supabase/blocks/mfa` lists, registers, renames and removes a user's passkeys. `createMfaController` and `createStepUpController` take `recoveryCodes: true` to read, generate and verify MFA recovery codes, which auth-js keeps behind `experimental.recoveryCodes` and hosted projects can't turn on yet.

`bsb.action({ idempotent: name })` runs a Server Action once per `$idempotencyKey` a form sends, claimed through `actions.idempotency` (`createIdempotency`), so a submit that `useOffline` replays or a double click returns the first call's data instead of writing twice. Repository reads and writes take a per-call `fetch` (postgrest-js 2.119 and later). Reads in a Server Components render stop when React ends the render (`cacheSignal()`), and writes never do. The clients better-supabase builds add `via=better-supabase/<version>` to `X-Client-Info` on supabase-js 2.120.

On Next.js 16.5, `bsb.public()` and remote-scope entries are not durable across deploys, because better-supabase and `@supabase/server` read their env by a computed name; doctor's BS646 skips 16.5 and the Cache Components page explains it. The OpenTelemetry page now uses supabase-js `tracePropagation` and keeps `tracedFetch()` for Auth. The library is tested against `@supabase/supabase-js` 2.120.0.
