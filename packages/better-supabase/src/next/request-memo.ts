import { workUnitAsyncStorage } from "next/dist/server/app-render/work-unit-async-storage.external.js";
import { cache } from "react";

/** The arguments a request memo keys on. */
export type MemoArg = string | number | boolean | null | undefined;

// React's `cache()` memoizes only while a Flight render is active. A Server
// Action body or a route handler has none, so the probe answers a new object on
// each call there.
const probe = cache((): object => ({}));

const renderMemoizes = (): boolean => {
  const first = probe();

  return first === probe();
};

/**
 * The request a memo outside a render keys on: Next's request store, which is
 * one object for the whole Server Action or route handler. `undefined` inside a
 * render (React's `cache()` has it), a cache scope, or outside Next.
 */
function requestStore(): object | undefined {
  const store = workUnitAsyncStorage.getStore();

  if (store?.type !== "request" || renderMemoizes()) {
    return undefined;
  }

  return store;
}

const keyOf = (args: readonly MemoArg[]): string =>
  args.map((arg) => (arg === undefined ? "u" : JSON.stringify(arg))).join(",");

/**
 * React's `cache()` that also memoizes in a Server Action body and a route
 * handler, per incoming request. A render keeps React's scope, so the re-render
 * after an action starts fresh.
 */
export function requestCache<A extends readonly MemoArg[], R>(
  fn: (...args: A) => R,
): (...args: A) => R {
  const rendered = cache(fn);
  const perRequest = new WeakMap<object, Map<string, { value: R }>>();

  return (...args: A): R => {
    const store = requestStore();

    if (!store) {
      return rendered(...args);
    }

    let memo = perRequest.get(store);

    if (!memo) {
      memo = new Map();
      perRequest.set(store, memo);
    }

    const key = keyOf(args);
    const found = memo.get(key);

    if (found) {
      return found.value;
    }

    const value = fn(...args);
    memo.set(key, { value });

    return value;
  };
}
