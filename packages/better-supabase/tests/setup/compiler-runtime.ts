import { createRequire } from "node:module";
import * as React from "react";

/**
 * `react/compiler-runtime` for the unit tests. A test that renders through
 * `tests/fixtures/hook-runtime.ts` mocks `react` with a `useMemoCache`, so the
 * compiled hooks keep their memo cache in that runtime's slots. Inside a real
 * React render it is React's own `c`. A test that calls a hook as a plain
 * function has no dispatcher, so the hook gets a fresh cache on each call and
 * memoizes nothing, as it ran before it was compiled.
 */

type MemoCache = (size: number) => unknown[];

const SENTINEL = Symbol.for("react.memo_cache_sentinel");

const INTERNALS =
  "__CLIENT_INTERNALS_DO_NOT_USE_OR_WARN_USERS_THEY_CANNOT_UPGRADE" as const;

// SAFETY: React's types name neither member; the `in` checks below read them
// only when the module, or a mock of it, has them.
const api: typeof React & {
  readonly useMemoCache?: MemoCache;
  readonly [INTERNALS]?: { readonly H: unknown };
} = React;

// The `in` check keeps a strict module mock from throwing on a missing export.
const fake = "useMemoCache" in React ? api.useMemoCache : undefined;

let real: MemoCache | undefined;

const reactCache = (): MemoCache => {
  // SAFETY: react/compiler-runtime is CommonJS and exports `c`.
  real ??= (
    createRequire(import.meta.url)("react/compiler-runtime") as {
      readonly c: MemoCache;
    }
  ).c;

  return real;
};

export const c: MemoCache = (size) => {
  if (fake) {
    return fake(size);
  }

  // React's `c` reads the dispatcher, which is null outside a render.
  const dispatcher = INTERNALS in React ? api[INTERNALS]?.H : undefined;

  return dispatcher === null || dispatcher === undefined
    ? Array.from({ length: size }, () => SENTINEL)
    : reactCache()(size);
};
