# 1276: An upload outlives a hidden Activity and stops on unmount

- Status: accepted
- Date: 2026-12-05

## Context

`useUpload` aborted the upload in flight from the cleanup of a `useEffect`.
With Cache Components, Next.js keeps a route the user left in a hidden
`<Activity>`: React destroys the route's effects and keeps its state. The
cleanup therefore aborted the upload when the user navigated away, and the
aborted call returns without touching the state, so the hook still said
`uploading` when the route was shown again, with nothing running.

A cleanup cannot tell a hide from an unmount: React calls it the same way for
both, and for Strict Mode's second effect run.

## Decision

The upload keeps running while its route is hidden. `useUpload` aborts from
the cleanup of a `useInsertionEffect` instead (`src/react/storage.ts`). React
destroys layout and passive effects on a hide and in Strict Mode, and
destroys insertion effects only when the component is deleted, so the abort
runs on a real unmount alone. Progress, the result and `onSuccess` or
`onError` arrive while the route is hidden, because state updates still reach
a hidden tree, and `abort()` and `reset()` work as before.

`tests/react/storage.test.ts` renders the hook in real React
(`tests/fixtures/react-root.ts`) inside `<Activity>`, with and without
`<StrictMode>`, and checks a hide, a show, a finish while hidden, `abort()`
while hidden and an unmount.

## Alternatives considered

Abort on hide and reset the status to `idle`. It fixes the stuck state with
documented behavior only, but the user loses an upload by opening another
page, although the route and its state are still there.

Never abort from a cleanup. A closed dialog would then keep uploading, which
changes what unmounting has always done.

Defer the abort and cancel it when the effect runs again. A hidden route's
effect runs again only when the route is shown, which can be minutes later,
so no delay separates a hide from an unmount.

## Consequences

React documents insertion effects for injecting styles, and that a hide
leaves them in place is how React 19.3.1 behaves
(`disappearLayoutEffects` and `disconnectPassiveEffect` skip them), not a
documented contract. If a React release changes it, the hide tests fail on
the bump; fall back to the first alternative then.

`onSuccess` and `onError` can now run while the route is hidden, so a
callback that reads the DOM of its own route should not assume it is visible.
