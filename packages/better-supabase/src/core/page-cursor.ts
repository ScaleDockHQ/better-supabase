interface PageCursorEntry {
  readonly items: readonly unknown[];
  readonly cursorAt: (index: number) => string | undefined;
}

const pageCursors = new WeakMap<object, PageCursorEntry>();

/**
 * Records how to build a continuation cursor for any kept row index of `page`,
 * so consumers like MCP result budgeting can truncate a cursor page in memory
 * without issuing a second query.
 */
export function attachPageCursor(
  page: object,
  items: readonly unknown[],
  cursorAt: (index: number) => string | undefined,
): void {
  pageCursors.set(page, { items, cursorAt });
}

/**
 * Derives the continuation cursor for `page.items[index]`, or `undefined` when
 * `page` has no attached cursor builder or its `items` array was replaced.
 */
export function pageCursorFor(
  page: Readonly<Record<string, unknown>>,
  index: number,
): string | undefined {
  const entry = pageCursors.get(page);

  if (!entry || entry.items !== page["items"]) {
    return undefined;
  }

  return entry.cursorAt(index);
}
