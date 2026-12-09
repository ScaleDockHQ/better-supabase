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

let sink: DefaultRead[] | undefined;

/** Notes a read of `path` while `collectDefaultReads` runs; a no-op otherwise. */
export function recordDefaultRead(
  path: string,
  same: boolean,
  fallback: unknown,
): void {
  sink?.push({ path, same, fallback: JSON.stringify(fallback) });
}

/** Runs `run` and returns what it returned with the default reads it made. */
export function collectDefaultReads<T>(run: () => T): {
  readonly value: T;
  readonly reads: readonly DefaultRead[];
} {
  const previous = sink;
  const reads: DefaultRead[] = [];
  sink = reads;

  try {
    return { value: run(), reads };
  } finally {
    sink = previous;
  }
}

/** Notes `reads` in the collector that is running, as a held render's own. */
export function replayDefaultReads(reads: readonly DefaultRead[]): void {
  sink?.push(...reads);
}
