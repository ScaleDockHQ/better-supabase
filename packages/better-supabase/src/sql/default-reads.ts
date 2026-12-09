/**
 * An entry a render read through an accessor that names its own fallback
 * (`ctx.flag`, `ctx.text`, `ctx.number`, `ctx.list`, `ctx.permissionKey`), and
 * whether the entry equals what that accessor gives without it. The fallback is
 * the render's own: nothing here knows a default.
 */
export interface DefaultRead {
  /** The entry as the config names it, `blocks.<instance>.options.<name>`. */
  readonly path: string;
  /** Whether the accessor gives the same value without the entry. */
  readonly same: boolean;
  /** What the accessor gives without the entry, as JSON. */
  readonly fallback: string;
}

const SINK_KEY: unique symbol = Symbol.for("better-supabase.default-reads");

// The bundle can hold this module twice (the `./sql` entry and the CLI chunks),
// so the collector lives on `globalThis`, where both copies find the same one.
// SAFETY: only this module writes SINK_KEY on globalThis, and it writes a list.
const shared = globalThis as { [SINK_KEY]?: DefaultRead[] | undefined };

/** Notes a read of `path` while `collectDefaultReads` runs; a no-op otherwise. */
export function recordDefaultRead(
  path: string,
  same: boolean,
  fallback: unknown,
): void {
  shared[SINK_KEY]?.push({ path, same, fallback: JSON.stringify(fallback) });
}

/** Runs `run` and returns what it returned with the default reads it made. */
export function collectDefaultReads<T>(run: () => T): {
  readonly value: T;
  readonly reads: readonly DefaultRead[];
} {
  const previous = shared[SINK_KEY];
  const reads: DefaultRead[] = [];
  shared[SINK_KEY] = reads;

  try {
    return { value: run(), reads };
  } finally {
    shared[SINK_KEY] = previous;
  }
}

/** Notes `reads` in the collector that is running, as a held render's own. */
export function replayDefaultReads(reads: readonly DefaultRead[]): void {
  shared[SINK_KEY]?.push(...reads);
}
