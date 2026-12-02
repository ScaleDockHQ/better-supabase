const RENDER_SIGNAL = Symbol.for("better-supabase.renderSignal");

/**
 * Returns the signal of the render the caller runs in, or `undefined` outside
 * one. `better-supabase/next` registers React's `cacheSignal()`.
 */
export type RenderSignal = () => AbortSignal | null | undefined;

interface RenderSignalSlot {
  [RENDER_SIGNAL]?: RenderSignal;
}

/**
 * Registers how a read finds the signal of the render it runs in, so the
 * request stops when React ends the render (a finished or aborted prerender). A
 * global slot, so a second copy of the library sees it too.
 */
export function setRenderSignal(source: RenderSignal | undefined): void {
  // SAFETY: the symbol key is this module's own slot on the global object.
  const slot = globalThis as RenderSignalSlot;

  if (source) {
    slot[RENDER_SIGNAL] = source;
  } else {
    delete slot[RENDER_SIGNAL];
  }
}

/**
 * The live signal of the current render, or `undefined`. A signal that has
 * already aborted is skipped: a read that starts after the render ended, such
 * as one in `after()`, has no render to stop with.
 */
export function renderSignal(): AbortSignal | undefined {
  // SAFETY: the symbol key is this module's own slot on the global object.
  const source = (globalThis as RenderSignalSlot)[RENDER_SIGNAL];

  if (!source) {
    return undefined;
  }

  let signal: AbortSignal | null | undefined;

  try {
    signal = source();
  } catch {
    // Outside React's request scope there is no render.
    return undefined;
  }

  return signal && !signal.aborted ? signal : undefined;
}

/**
 * `signal` and the current render's signal combined, for a read. Writes keep
 * only their own signal: a render that ends must never cut a write short.
 */
export function withRenderSignal(
  signal: AbortSignal | undefined,
): AbortSignal | undefined {
  const render = renderSignal();

  if (!render) {
    return signal;
  }

  return signal ? AbortSignal.any([signal, render]) : render;
}
