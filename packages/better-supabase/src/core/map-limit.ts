/**
 * Calls in flight at once at a fan-out whose width grows with the data (one
 * call per subscriber, subject or authorization request). It matches the
 * executor's default `concurrency` (ADR 1312).
 */
export const FAN_OUT_LIMIT = 8;

/**
 * `Promise.all(items.map(fn))` with at most `limit` calls of `fn` in flight.
 * The results keep the input order. Like `Promise.all`, it rejects with the
 * first rejection as soon as it happens; after it, no further item starts.
 */
export async function mapLimit<T, R>(
  items: readonly T[],
  limit: number,
  fn: (item: T, index: number) => Promise<R>,
): Promise<R[]> {
  const results: R[] = Array.from({ length: items.length });
  let next = 0;
  let failed = false;

  const lane = async (): Promise<void> => {
    while (!failed && next < items.length) {
      const index = next;
      next += 1;

      try {
        results[index] = await fn(items[index]!, index);
      } catch (cause) {
        failed = true;
        throw cause;
      }
    }
  };

  const lanes = Number.isNaN(limit)
    ? 1
    : Math.min(Math.max(1, Math.floor(limit)), items.length);

  await Promise.all(Array.from({ length: lanes }, lane));

  return results;
}
