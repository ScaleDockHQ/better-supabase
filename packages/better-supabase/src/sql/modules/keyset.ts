/**
 * Keyset paging on a timestamp and a unique id. A list orders by `(at desc, id
 * desc)` and continues below the previous page's last row, so rows that share a
 * timestamp are never skipped or repeated.
 */

/**
 * Sorts before every uuid: a cursor without an id keeps rows strictly before
 * its time.
 */
export const MIN_UUID = "'00000000-0000-0000-0000-000000000000'::uuid";

/**
 * Sorts after every uuid: a cursor without an id keeps rows strictly after its
 * time.
 */
export const MAX_UUID = "'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid";

/**
 * The rows before the cursor `(cursorAt, cursorId)` in `(at desc, id desc)`
 * order, or every row when `cursorAt` is null. A null `cursorId` compares as
 * `lowest`, the nil uuid unless the id is not a uuid.
 */
export function keysetBefore(
  at: string,
  id: string,
  cursorAt: string,
  cursorId: string,
  lowest: string = MIN_UUID,
): string {
  return `(${cursorAt} is null or (${at}, ${id}) < (${cursorAt}, coalesce(${cursorId}, ${lowest})))`;
}

/**
 * The rows after the cursor `(cursorAt, cursorId)` in `(at, id)` order, or
 * every row when `cursorAt` is null. A null `cursorId` compares as `highest`.
 */
export function keysetAfter(
  at: string,
  id: string,
  cursorAt: string,
  cursorId: string,
  highest: string = MAX_UUID,
): string {
  return `(${cursorAt} is null or (${at}, ${id}) > (${cursorAt}, coalesce(${cursorId}, ${highest})))`;
}
