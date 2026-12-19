// Resolved via package.json "imports" so React Native / Hermes takes the
// static fallback without dynamic import() syntax while all other runtimes
// keep the native dynamic import.
export { importOptionalPeer } from "#optional-peer";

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
