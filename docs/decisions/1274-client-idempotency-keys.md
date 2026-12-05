# 1274: The action hooks send an idempotency key when asked to

- Status: accepted
- Date: 2026-12-05

## Context

`bsb.action({ idempotent })` runs its body once per `$idempotencyKey`
(`src/next/action-idempotency.ts`), so a submit that Next.js `useOffline`
replays after a dropped connection does not create a second row. Nothing on the
client sent the key. The docs told apps to keep a key in state and render a
hidden field, and the example's Add customer dialog did that by hand.

## Decision

`UseActionOptions` gains `idempotent?: boolean`, and `useActionForm` and
`useOptimisticAction` take the same option. With it on, each `run` and each
submit sends a new key: `withIdempotencyKey` in `src/core/idempotency-key.ts`
copies the `FormData` or the plain input object and adds `$idempotencyKey`.
A replay of that request carries the same key, and the next submit a new one.

The option is off by default, because a Server Action that was not made with
`bsb.action` would receive a field it does not know. The run keeps the input
as passed: `pendingInputs`, `onSuccess`, `onError` and the `update` reducer of
`useOptimisticAction` never see the key. An input that already has a key keeps
it, and an input that is neither `FormData` nor a plain object is sent without
one. The key is `crypto.randomUUID()`, or 32 hex characters from
`crypto.getRandomValues` on an insecure origin.

The option lives in `createActionRunner` too, so `useAction` in the Vue,
Svelte and Solid bindings takes it. `IDEMPOTENCY_FIELD` moves to the new core
module and `src/next/action-idempotency.ts` re-exports it.

## Alternatives considered

One key per form that changes after a success, as the hand-written field did.
A double submit would then answer `conflict` instead of creating two rows, but
the hook would have to hold the key across runs and decide when a failed run
frees it, and `useAction` has no form to tie the key to. A new key per run has
one rule, and a form already disables its button while `pending`.

On by default for `useActionForm`. It would change what existing actions
receive.

A separate `useIdempotentAction` hook. The option is one line in each hook and
keeps the three hooks' shapes the same.

## Consequences

An app turns the server side on with `idempotent` and `actions.idempotency`,
and the client side with one option. Each binding entry grows by the helper:
about 840 B gzip in the unminified `./react`, `./vue`, `./solid`, `./svelte`
and `./react/native` entries, and about 380 B gzip in a minified route of the
Next.js example (ADR 1273 has the baselines).

Two clicks are still two calls. If apps ask for a key that survives a retry
after a thrown error, add it as a second option.
