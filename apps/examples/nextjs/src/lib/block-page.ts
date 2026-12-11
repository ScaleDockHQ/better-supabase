import type { PageOptions } from "better-supabase/blocks";

import type { Mutable } from "@/lib/block-status-list";

/** One page of a block list, with the cursor of the next one. */
export interface BlockPage<Row> {
  readonly items: readonly Row[];
  readonly nextCursor: string | null;
}

/**
 * The block page options of a list query: its search text, the opaque cursor
 * `after` holds (a block page's `nextCursor`, passed back unchanged), `limit`
 * rows, and the selected values of each facet as list filters (a facet with no
 * value leaves its filter off).
 */
export function pageOptionsOf(
  query: {
    readonly q?: string | undefined;
    readonly after?: string | undefined;
  },
  limit: number,
  filters: Readonly<Record<string, readonly string[]>> = {},
): PageOptions {
  const options: Mutable<PageOptions> = { limit };

  if (query.q !== undefined) {
    options.q = query.q;
  }

  if (query.after !== undefined && query.after !== "") {
    options.after = query.after;
  }

  const set = Object.fromEntries(
    Object.entries(filters).filter(([, values]) => values.length > 0),
  );

  if (Object.keys(set).length > 0) {
    options.filters = set;
  }

  return options;
}
