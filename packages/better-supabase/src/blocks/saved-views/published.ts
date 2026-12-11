import type { ListPage } from "../../core/block-helpers.ts";
import type { Result } from "../../core/result.ts";
import type { SavedViews } from "./saved-views.ts";
import type {
  PublishedChannel,
  PublishedColumn,
  PublishedView,
} from "./types.ts";

import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { isRecord } from "../shared.ts";

/** What a runner receives: one published view and the page to read. */
export interface PublishedRunInput {
  readonly organizationId: string;
  readonly view: PublishedView;
  /** The view's stored query, without a page. */
  readonly query: Readonly<Record<string, unknown>>;
  /** At most the view's row cap. */
  readonly limit: number;
  /** The previous page's `nextCursor`. */
  readonly after?: readonly string[];
}

/**
 * Reads one page of a list as the caller (a repository `page` or a page
 * function over the caller's client), so RLS and field masking decide the
 * rows.
 */
export type PublishedRunner = (
  input: PublishedRunInput,
) => PromiseLike<Result<ListPage<Record<string, unknown>>>>;

export interface PublishedViewsOptions {
  /** The saved views client of the caller (its transport carries their token). */
  readonly views: Pick<SavedViews, "getPublished" | "logRun" | "published">;
  /** The runner of each list, by the list's key (`SavedView.list`). */
  readonly runners: Readonly<Record<string, PublishedRunner>>;
  /**
   * Whether the caller may read a list. A published view of a list they may not
   * read is hidden from `tools` and refused by `run`. Without it the runner's
   * own rights decide, which yields no rows.
   */
  readonly canRead?: (list: string) => boolean | PromiseLike<boolean>;
}

/** One page of a published view, columns projected and capped. */
export interface PublishedPage {
  readonly toolName: string;
  readonly version: number;
  readonly columns: readonly PublishedColumn[];
  readonly rows: readonly Record<string, unknown>[];
  readonly hasMore: boolean;
  readonly nextCursor: readonly string[] | null;
}

export interface PublishedRunOptions {
  readonly organizationId: string;
  readonly toolName: string;
  /** Default and maximum: the view's row cap. */
  readonly limit?: number;
  readonly after?: readonly string[];
  /** Default `api`. */
  readonly channel?: PublishedChannel;
}

/** A published view as a tool definition for an MCP server. */
export interface PublishedTool {
  readonly name: string;
  readonly title: string;
  readonly description: string;
  readonly inputSchema: Readonly<Record<string, unknown>>;
  readonly outputSchema: Readonly<Record<string, unknown>>;
  /** Tools of a published view only read. */
  readonly annotations: { readonly readOnlyHint: true };
  readonly view: PublishedView;
}

export interface PublishedViews {
  /** The tools the caller may see, by tool name. Read again for every list. */
  tools(input: {
    organizationId: string;
  }): AsyncResult<readonly PublishedTool[]>;
  /** Runs a published view as the caller and logs the read. */
  run(options: PublishedRunOptions): AsyncResult<PublishedPage>;
}

const JSON_TYPES: Readonly<Record<PublishedColumn["type"], string>> = {
  text: "string",
  number: "number",
  boolean: "boolean",
  date: "string",
  datetime: "string",
  json: "object",
};

/** The JSON Schema of one column's value. A column can be null. */
function columnSchema(column: PublishedColumn): Record<string, unknown> {
  return column.type === "json"
    ? {}
    : {
        type: [JSON_TYPES[column.type], "null"],
        ...(column.type === "date" ? { format: "date" } : {}),
        ...(column.type === "datetime" ? { format: "date-time" } : {}),
      };
}

/** The tool definition of one published view. */
export function publishedTool(view: PublishedView): PublishedTool {
  return {
    name: view.toolName,
    title: view.name,
    description: `${view.description} Read-only. Version ${String(view.version)}, up to ${String(view.rowCap)} rows a call.`,
    inputSchema: {
      type: "object",
      properties: {
        limit: {
          type: "integer",
          minimum: 1,
          maximum: view.rowCap,
          description: "How many rows to return.",
        },
        after: {
          type: "array",
          items: { type: "string" },
          description: "The nextCursor of the previous page.",
        },
      },
      additionalProperties: false,
    },
    outputSchema: {
      type: "object",
      properties: {
        rows: {
          type: "array",
          items: {
            type: "object",
            properties: Object.fromEntries(
              view.columns.map((column) => [column.name, columnSchema(column)]),
            ),
            required: view.columns.map((column) => column.name),
            additionalProperties: false,
          },
        },
        hasMore: { type: "boolean" },
        nextCursor: { type: ["array", "null"], items: { type: "string" } },
      },
      required: ["rows", "hasMore", "nextCursor"],
    },
    annotations: { readOnlyHint: true },
    view,
  };
}

/** The value at a dotted path of a row, or null. */
function valueAt(
  row: Readonly<Record<string, unknown>>,
  name: string,
): unknown {
  let current: unknown = row;

  for (const part of name.split(".")) {
    if (!isRecord(current) || !Object.hasOwn(current, part)) {
      return null;
    }

    current = current[part];
  }

  return current ?? null;
}

/**
 * Keeps only the published columns, in order. A column the row lacks is null,
 * so a masked or missing value never leaks a different key.
 */
export function projectRow(
  row: Readonly<Record<string, unknown>>,
  columns: readonly PublishedColumn[],
): Record<string, unknown> {
  return Object.fromEntries(
    columns.map((column) => [column.name, valueAt(row, column.name)]),
  );
}

function limitIssue(
  limit: number | undefined,
  cap: number,
): string | undefined {
  if (limit === undefined) {
    return undefined;
  }

  return Number.isInteger(limit) && limit >= 1 && limit <= cap
    ? undefined
    : `limit must be a whole number from 1 to ${String(cap)}`;
}

/**
 * Publishes saved views through one client: the tool list for MCP, and a run
 * that reads the list as the caller. Unpublishing takes effect on the next
 * call, because every call reads the view from the database.
 */
export function createPublishedViews(
  options: PublishedViewsOptions,
): PublishedViews {
  const readable = async (list: string): Promise<boolean> =>
    options.canRead === undefined ? true : options.canRead(list);

  return {
    tools: ({ organizationId }) =>
      AsyncResult.from(async () => {
        const found = await options.views.published({ organizationId });

        if (!found.ok) {
          return found;
        }

        const tools: PublishedTool[] = [];

        for (const view of found.data) {
          if (
            options.runners[view.list] !== undefined &&
            (await readable(view.list))
          ) {
            tools.push(publishedTool(view));
          }
        }

        return ok(tools);
      }),
    run: (call) =>
      AsyncResult.from(async () => {
        const found = await options.views.getPublished({
          organizationId: call.organizationId,
          toolName: call.toolName,
        });

        if (!found.ok) {
          return found;
        }

        const view = found.data;
        const runner = options.runners[view.list];

        if (runner === undefined || !(await readable(view.list))) {
          return err(
            dbError("not_found", `no published view is named ${call.toolName}`),
          );
        }

        const issue = limitIssue(call.limit, view.rowCap);

        if (issue !== undefined) {
          return err(
            dbError("validation", issue, { issues: [{ message: issue }] }),
          );
        }

        const page = await runner({
          organizationId: call.organizationId,
          view,
          query: view.state.query ?? {},
          limit: call.limit ?? view.rowCap,
          ...(call.after === undefined ? {} : { after: call.after }),
        });

        if (!page.ok) {
          return page;
        }

        // The runner may ignore the limit; the contract still caps the rows.
        const cap = call.limit ?? view.rowCap;
        const items = page.data.items.slice(0, cap);

        const rows = items.map((row) => projectRow(row, view.columns));

        // Fail closed: a read that cannot be logged does not return rows.
        const logged = await options.views.logRun({
          id: view.id,
          rows: rows.length,
          channel: call.channel ?? "api",
        });

        if (!logged.ok) {
          return logged;
        }

        return ok({
          toolName: view.toolName,
          version: view.version,
          columns: view.columns,
          rows,
          hasMore: page.data.hasMore || page.data.items.length > cap,
          nextCursor: page.data.nextCursor,
        });
      }),
  };
}

const FORMULA_START = /^[=+\-@\t\r]/u;

function csvCell(value: unknown, column: PublishedColumn): string {
  if (value === null || value === undefined) {
    return "";
  }

  let text =
    typeof value === "string"
      ? value
      : typeof value === "number" || typeof value === "boolean"
        ? String(value)
        : JSON.stringify(value);

  // A spreadsheet runs a text cell that starts with = + - @ as a formula.
  if (column.type === "text" && FORMULA_START.test(text)) {
    text = `'${text}`;
  }

  return /[",\r\n]/u.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
}

/** One page as CSV (RFC 4180): a header row, then CRLF-separated rows. */
export function publishedCsv(page: PublishedPage): string {
  const lines = [
    page.columns
      .map((column) => csvCell(column.name, { name: "", type: "json" }))
      .join(","),
    ...page.rows.map((row) =>
      page.columns.map((column) => csvCell(row[column.name], column)).join(","),
    ),
  ];

  return `${lines.join("\r\n")}\r\n`;
}

/**
 * One page as an OData-style JSON feed: `value` holds the rows and
 * `@odata.nextLink` the next page. Power BI and Excel read it through their
 * OData and JSON connectors.
 */
export function publishedOData(
  page: PublishedPage,
  feed: { readonly url: string; readonly nextLink?: string | undefined },
): Record<string, unknown> {
  return {
    "@odata.context": `${feed.url}/$metadata#${page.toolName}`,
    "@bsb.version": page.version,
    value: page.rows,
    ...(feed.nextLink === undefined
      ? {}
      : { "@odata.nextLink": feed.nextLink }),
  };
}
