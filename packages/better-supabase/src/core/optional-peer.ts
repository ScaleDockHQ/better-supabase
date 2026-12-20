// The build rewrites this import to the package's `#optional-peer` import, so
// React Native and Hermes get the fallback without a dynamic import() while
// every other runtime keeps the native one. Source runs (scripts, tests) load
// the runtime file directly, because nothing is built yet.
export { importOptionalPeer } from "./optional-peer-runtime.ts";

/**
 * Runs `load` once and shares the promise. A rejection is not kept, so the next
 * call tries again.
 */
export function memoized<T>(load: () => Promise<T>): () => Promise<T> {
  let promise: Promise<T> | undefined;

  return () =>
    (promise ??= load().catch((cause: unknown) => {
      promise = undefined;
      throw cause;
    }));
}
