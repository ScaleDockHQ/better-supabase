import * as react from "react";

import type { RenderSignal } from "../core/render-signal.ts";

import { setRenderSignal } from "../core/render-signal.ts";

/**
 * React's `cacheSignal()` (19.2 and later), or `undefined` on an older React.
 * The `in` check keeps a strict module mock from throwing on a missing export.
 */
export function reactCacheSignal(): RenderSignal | undefined {
  if (!("cacheSignal" in react) || typeof react.cacheSignal !== "function") {
    return undefined;
  }

  const read = react.cacheSignal;

  // React documents cacheSignal() as an AbortSignal, or null outside a Server
  // Components render; its types name an opaque CacheSignal, so check it.
  return () => {
    const signal: unknown = read();

    return signal instanceof AbortSignal ? signal : null;
  };
}

/**
 * Makes reads stop when React ends the Server Components render they run in. A
 * Server Action body, a route handler and `after()` have no render, so their
 * reads are untouched.
 */
export function registerRenderSignal(): void {
  setRenderSignal(reactCacheSignal());
}
