# 1275: Read the latest values through Effect Events and compile every hook strictly in tests

- Status: accepted
- Date: 2026-12-05

## Context

Most hooks kept the latest props in a ref written in `useLayoutEffect`, and
two hooks (`usePending` in `src/react/sign-in.ts` and `useUpload`
in `src/react/storage.ts`) wrote the ref during render behind a lint
suppression that said the React peer range predates `useEffectEvent`. The peer
is `^19.3.1`, which has it.

`test:compiled` runs the hook tests on React Compiler output, but its setup
compiled only part of the hook files (not `src/blocks/react-*.ts`,
`src/ai-sdk/react` or `src/ai-sdk/workflow-react`) and used
`panicThreshold: "none"`, so a function the compiler skipped went unnoticed.
A strict run found four: the two render-time ref writes, and `useAction` and
`useImage`, which had a conditional inside `try` or `catch`. An app with the
compiler on ran those four without memoization.

## Decision

A hook that reads the latest props from an effect, or from a callback an
effect registers, reads them through `useEffectEvent`: `useBroadcast`,
`useLiveQuery`, `useLiveCount`, `usePresence`, `useSignedUrl`, `useImage`,
`useBlockEvent`, both `SessionProvider`s, `useAuthDeepLinks`,
`useSessionWatch`, `useAuthRouter` and `useOfflineConnection`. An Effect Event
is never a dependency: it is a new function on each render.

A hook whose latest props are read from a function the app calls from an event
handler keeps the ref, written in `useLayoutEffect`: `useAction`,
`useOptimisticAction`, `usePending`, `useUpload` and `useOAuth`. React allows
an Effect Event to be called only from effects. `useLatest` stays exported for
the same case in app code.

`tests/setup/react-compiler.ts` compiles every file with a hook or component
with `panicThreshold: "all_errors"`, and `test:compiled` also runs the AI SDK
hook tests and `tests/setup/react-compiler.test.ts`. The conditionals of
`useAction` and `useImage` move into module-level helpers. The test runtimes
(`tests/fixtures/hook-runtime.ts`, `tests/react/hooks.test.ts`) return a new
function from `useEffectEvent` on each render that calls the latest callback,
as React does, which is how the tests caught an Effect Event left in a
dependency array.

## Alternatives considered

Move every latest ref to `useEffectEvent`. Calling one from an event handler
breaks React's rule for them, and React may enforce it.

Keep `panicThreshold: "none"` and read the compiler's log. A log nobody reads
is how four hooks went uncompiled.

## Consequences

A hook the compiler would skip fails `test:compiled`, so fix the hook (move a
conditional out of `try`, keep ref writes in effects) instead of loosening the
threshold. A new hook file outside the folders the setup lists needs a new
entry in its pattern.
