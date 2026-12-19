import type {
  PostgrestError,
  PostgrestResponseSuccess,
} from "@supabase/postgrest-js";

/** A request the fake client recorded, in PostgREST terms. */
export interface FakeRequest {
  readonly method: "GET" | "POST" | "PATCH" | "DELETE";
  /** `/table` or `/rpc/name`. */
  readonly path: string;
  readonly schema: string;
  /** Filters, ordering and paging as PostgREST query parameters. */
  readonly query: Readonly<Record<string, string>>;
  readonly body?: unknown;
  /**
   * The `Prefer` header values the call implies, such as
   * `resolution=merge-duplicates`.
   */
  readonly prefer: readonly string[];
  /**
   * Every query parameter in order, repeats included (two filters on one
   * column, such as `gte` and `lte`, share a key). Set by
   * `createFakePostgrest`, which sees the wire.
   */
  readonly params?: URLSearchParams;
  /** The request headers, lower case. Set by `createFakePostgrest`. */
  readonly headers?: Readonly<Record<string, string>>;
}

/**
 * A reply's error: postgrest-js's `PostgrestError` fields, with only `message`
 * required.
 */
type FakeReplyError = Readonly<
  Pick<PostgrestError, "message"> &
    Partial<Pick<PostgrestError, "code" | "details" | "hint">>
>;

export interface FakeReply {
  readonly data?: PostgrestResponseSuccess<unknown>["data"];
  readonly error?: FakeReplyError;
  readonly count?: PostgrestResponseSuccess<unknown>["count"];
  /**
   * The HTTP status to answer with: 400 by default for an `error`, otherwise
   * what PostgREST would send (200, 201 or 204). Set it to answer 401, 403, 409
   * or a 5xx.
   */
  readonly status?: number;
}

export type FakeHandler = (
  request: FakeRequest,
) => FakeReply | Promise<FakeReply>;

interface Settled {
  readonly data: unknown;
  readonly error: FakeReply["error"] | null;
  readonly count: number | null;
  readonly status: number;
  readonly statusText: string;
}

type Cardinality = "many" | "single" | "maybe";

type CountOption = "exact" | "planned" | "estimated";

function abortedSettled(reason: unknown): Settled {
  const error =
    reason instanceof Error
      ? reason
      : new DOMException(
          typeof reason === "string" && reason.length > 0
            ? reason
            : "This operation was aborted",
          "AbortError",
        );

  const name = error.name || "AbortError";
  const message = `${name}: ${error.message}`;

  return {
    data: null,
    error: {
      message,
      details: error.stack ?? message,
      hint: "Request was aborted (timeout or manual cancellation)",
      code: "",
    },
    count: null,
    status: 0,
    statusText: "",
  };
}

/** PostgREST's answer to `.single()` when the result is not exactly one row. */
function pgrst116(rows: number) {
  return {
    message: "JSON object requested, multiple (or no) rows returned",
    code: "PGRST116",
    details: `The result contains ${rows} rows`,
    hint: "",
  } as const;
}

const RESERVED = /[,()]/;

/**
 * A list item the way supabase-js writes it: quoted when it holds `,`, `(` or
 * `)`.
 */
function listItem(value: unknown): string {
  const text =
    typeof value === "object" && value !== null
      ? JSON.stringify(value)
      : String(value);

  return RESERVED.test(text) ? `"${text.replaceAll('"', '\\"')}"` : text;
}

function filterValue(operator: string, value: unknown): string {
  if (Array.isArray(value)) {
    const items = value.map(listItem).join(",");

    return operator === "cs" || operator === "cd" || operator === "ov"
      ? `{${items}}`
      : `(${items})`;
  }

  // A JSON object for `cs` and `cd` on a jsonb column.
  if (typeof value === "object" && value !== null) {
    return JSON.stringify(value);
  }

  return String(value);
}

class FakeQuery implements PromiseLike<Settled> {
  private readonly query: Record<string, string> = {};
  private cardinality: Cardinality = "many";
  private countMode: CountOption | undefined;
  private isHead = false;
  private signal: AbortSignal | undefined;
  private body: unknown;
  private readonly prefer: string[] = [];
  private readonly joined = new Set<string>();

  private readonly handler: FakeHandler;
  private readonly sink: FakeRequest[];
  private method: FakeRequest["method"];
  private readonly path: string;
  private readonly schemaName: string;

  constructor(
    handler: FakeHandler,
    sink: FakeRequest[],
    method: FakeRequest["method"],
    path: string,
    schemaName: string,
  ) {
    this.handler = handler;
    this.sink = sink;
    this.method = method;
    this.path = path;
    this.schemaName = schemaName;
  }

  /**
   * Sets a filter. A second filter on the same column (`gte` then `lte`, or two
   * `or` groups) moves both into `and=(...)`, as the query record holds one
   * value per key and PostgREST reads `and` as the conjunction of its members.
   */
  private setFilter(key: string, expression: string): this {
    const member = (value: string): string =>
      key === "or" ? `or${value}` : `${key}.${value}`;

    const existing = this.query[key];

    if (existing === undefined && !this.joined.has(key)) {
      this.query[key] = expression;

      return this;
    }

    const parts = [
      ...(existing === undefined ? [] : [member(existing)]),
      member(expression),
    ];

    delete this.query[key];
    this.joined.add(key);

    const and = this.query["and"];

    this.query["and"] =
      and === undefined
        ? `(${parts.join(",")})`
        : `${and.slice(0, -1)},${parts.join(",")})`;

    return this;
  }

  select(
    columns = "*",
    options: { readonly count?: CountOption; readonly head?: boolean } = {},
  ): this {
    this.query["select"] = columns;

    if (options.count !== undefined) {
      this.countMode = options.count;
    }

    if (options.head === true) {
      this.isHead = true;
    }

    return this;
  }

  insert(
    values: unknown,
    options: {
      readonly count?: CountOption;
      readonly defaultToNull?: boolean;
    } = {},
  ): this {
    this.method = "POST";
    this.body = values;

    if (options.defaultToNull === false) {
      this.prefer.push("missing=default");
    }

    if (options.count !== undefined) {
      this.countMode = options.count;
    }

    return this;
  }

  upsert(
    values: unknown,
    options: {
      readonly onConflict?: string;
      readonly ignoreDuplicates?: boolean;
      readonly count?: CountOption;
      readonly defaultToNull?: boolean;
    } = {},
  ): this {
    this.method = "POST";
    this.body = values;
    this.prefer.push(
      options.ignoreDuplicates === true
        ? "resolution=ignore-duplicates"
        : "resolution=merge-duplicates",
    );

    if (options.defaultToNull === false) {
      this.prefer.push("missing=default");
    }

    if (options.onConflict) {
      this.query["on_conflict"] = options.onConflict;
    }

    if (options.count !== undefined) {
      this.countMode = options.count;
    }

    return this;
  }

  update(
    values: unknown,
    options: { readonly count?: CountOption } = {},
  ): this {
    this.method = "PATCH";
    this.body = values;

    if (options.count !== undefined) {
      this.countMode = options.count;
    }

    return this;
  }

  delete(options: { readonly count?: CountOption } = {}): this {
    this.method = "DELETE";

    if (options.count !== undefined) {
      this.countMode = options.count;
    }

    return this;
  }

  eq(column: string, value: unknown): this {
    return this.filter(column, "eq", value);
  }

  neq(column: string, value: unknown): this {
    return this.filter(column, "neq", value);
  }

  gt(column: string, value: unknown): this {
    return this.filter(column, "gt", value);
  }

  gte(column: string, value: unknown): this {
    return this.filter(column, "gte", value);
  }

  lt(column: string, value: unknown): this {
    return this.filter(column, "lt", value);
  }

  lte(column: string, value: unknown): this {
    return this.filter(column, "lte", value);
  }

  like(column: string, value: unknown): this {
    return this.filter(column, "like", value);
  }

  ilike(column: string, value: unknown): this {
    return this.filter(column, "ilike", value);
  }

  is(column: string, value: unknown): this {
    return this.filter(column, "is", value);
  }

  contains(column: string, value: unknown): this {
    return this.filter(column, "cs", value);
  }

  containedBy(column: string, value: unknown): this {
    return this.filter(column, "cd", value);
  }

  overlaps(column: string, value: unknown): this {
    return this.filter(column, "ov", value);
  }

  in(column: string, values: readonly unknown[]): this {
    return this.setFilter(column, `in.${filterValue("in", values)}`);
  }

  not(column: string, operator: string, value: unknown): this {
    return this.setFilter(
      column,
      `not.${operator}.${filterValue(operator, value)}`,
    );
  }

  or(filters: string): this {
    return this.setFilter("or", `(${filters})`);
  }

  match(values: Readonly<Record<string, unknown>>): this {
    for (const [column, value] of Object.entries(values)) {
      this.setFilter(column, `eq.${String(value)}`);
    }

    return this;
  }

  filter(column: string, operator: string, value: unknown): this {
    return this.setFilter(
      column,
      `${operator}.${filterValue(operator, value)}`,
    );
  }

  isDistinct(column: string, value: unknown): this {
    return this.filter(column, "isdistinct", value);
  }

  textSearch(
    column: string,
    query: string,
    options: {
      readonly config?: string;
      readonly type?: "plain" | "phrase" | "websearch";
    } = {},
  ): this {
    const operator =
      options.type === undefined
        ? "fts"
        : { plain: "plfts", phrase: "phfts", websearch: "wfts" }[options.type];

    return this.setFilter(
      column,
      `${operator}${options.config ? `(${options.config})` : ""}.${query}`,
    );
  }

  rangeGt(column: string, range: string): this {
    return this.filter(column, "sr", range);
  }

  rangeGte(column: string, range: string): this {
    return this.filter(column, "nxl", range);
  }

  rangeLt(column: string, range: string): this {
    return this.filter(column, "sl", range);
  }

  rangeLte(column: string, range: string): this {
    return this.filter(column, "nxr", range);
  }

  rangeAdjacent(column: string, range: string): this {
    return this.filter(column, "adj", range);
  }

  likeAllOf(column: string, patterns: readonly string[]): this {
    return this.setFilter(column, `like(all).{${patterns.join(",")}}`);
  }

  likeAnyOf(column: string, patterns: readonly string[]): this {
    return this.setFilter(column, `like(any).{${patterns.join(",")}}`);
  }

  ilikeAllOf(column: string, patterns: readonly string[]): this {
    return this.setFilter(column, `ilike(all).{${patterns.join(",")}}`);
  }

  ilikeAnyOf(column: string, patterns: readonly string[]): this {
    return this.setFilter(column, `ilike(any).{${patterns.join(",")}}`);
  }

  order(
    column: string,
    options: {
      readonly ascending?: boolean;
      readonly nullsFirst?: boolean;
    } = {},
  ): this {
    const part = `${column}.${options.ascending === false ? "desc" : "asc"}${
      options.nullsFirst === undefined
        ? ""
        : options.nullsFirst
          ? ".nullsfirst"
          : ".nullslast"
    }`;

    this.query["order"] = this.query["order"]
      ? `${this.query["order"]},${part}`
      : part;

    return this;
  }

  limit(count: number): this {
    this.query["limit"] = String(count);

    return this;
  }

  range(from: number, to: number): this {
    this.query["offset"] = String(from);
    this.query["limit"] = String(to - from + 1);

    return this;
  }

  single(): this {
    this.cardinality = "single";

    return this;
  }

  maybeSingle(): this {
    this.cardinality = "maybe";

    return this;
  }

  abortSignal(signal: AbortSignal): this {
    this.signal = signal;

    return this;
  }

  /**
   * `.rpc()` arguments for a GET or HEAD are query parameters; for a POST, the
   * body.
   */
  withRpcArgs(
    args: unknown,
    options: {
      readonly head?: boolean;
      readonly get?: boolean;
      readonly count?: CountOption;
    } = {},
  ): this {
    if (options.head === true) {
      this.isHead = true;
    }

    if (options.count !== undefined) {
      this.countMode = options.count;
    }

    if (options.head === true || options.get === true) {
      this.method = "GET";

      for (const [key, value] of Object.entries(
        typeof args === "object" && args !== null ? args : {},
      )) {
        this.query[key] = String(value);
      }
    } else {
      this.method = "POST";
      this.body = args;
    }

    return this;
  }

  private async run(): Promise<Settled> {
    if (this.signal?.aborted) {
      return abortedSettled(this.signal.reason);
    }

    const request: FakeRequest = {
      method: this.method,
      path: this.path,
      schema: this.schemaName,
      query: { ...this.query },
      prefer: [...this.prefer],
      ...(this.body === undefined ? {} : { body: this.body }),
    };

    this.sink.push(request);

    let reply: FakeReply;

    if (this.signal === undefined) {
      reply = await this.handler(request);
    } else {
      const { signal } = this;
      let onAbort: (() => void) | undefined;

      try {
        reply = await Promise.race([
          Promise.resolve(this.handler(request)),
          new Promise<never>((_, reject) => {
            onAbort = (): void => {
              const reason: unknown = signal.reason;

              reject(
                reason instanceof Error
                  ? reason
                  : new DOMException(
                      reason === undefined
                        ? "This operation was aborted"
                        : String(reason),
                      "AbortError",
                    ),
              );
            };

            signal.addEventListener("abort", onAbort, { once: true });
          }),
        ]);
      } catch (error) {
        if (signal.aborted) {
          return abortedSettled(signal.reason ?? error);
        }

        throw error;
      } finally {
        if (onAbort !== undefined) {
          signal.removeEventListener("abort", onAbort);
        }
      }
    }

    if (reply.error) {
      return {
        data: null,
        error: reply.error,
        count: null,
        status: reply.status ?? 400,
        statusText: reply.status === undefined ? "Bad Request" : "",
      };
    }

    // SAFETY: Array.isArray narrowed it; the elements are opaque rows.
    const rows = Array.isArray(reply.data)
      ? (reply.data as unknown[])
      : undefined;

    const count =
      this.countMode === undefined ? null : (reply.count ?? rows?.length ?? 0);

    if (this.isHead) {
      return {
        data: null,
        error: null,
        count,
        status: reply.status ?? 200,
        statusText: reply.status === undefined ? "OK" : "",
      };
    }

    let { data } = reply;

    if (
      this.cardinality === "single" &&
      !rows &&
      (data === null || data === undefined)
    ) {
      return {
        data: null,
        error: pgrst116(0),
        count: null,
        status: 406,
        statusText: "Not Acceptable",
      };
    }

    if (this.cardinality !== "many" && rows) {
      if (rows.length === 1) {
        data = rows[0];
      } else if (this.cardinality === "maybe" && rows.length === 0) {
        data = null;
      } else {
        return {
          data: null,
          error: pgrst116(rows.length),
          count: null,
          status: 406,
          statusText: "Not Acceptable",
        };
      }
    }

    return {
      data: data ?? null,
      error: null,
      count,
      status: reply.status ?? 200,
      statusText: reply.status === undefined ? "OK" : "",
    };
  }

  // oxlint-disable-next-line unicorn/no-thenable -- supabase-js builders are awaited
  then<R1 = Settled, R2 = never>(
    onfulfilled?: ((value: Settled) => R1 | PromiseLike<R1>) | null,
    onrejected?: ((reason: unknown) => R2 | PromiseLike<R2>) | null,
  ): PromiseLike<R1 | R2> {
    return this.run().then(onfulfilled, onrejected);
  }
}

export interface FakeClient {
  /** Every request, in order. */
  readonly requests: readonly FakeRequest[];
  from(table: string): FakeQuery;
  rpc(
    name: string,
    args?: unknown,
    options?: {
      readonly head?: boolean;
      readonly get?: boolean;
      readonly count?: CountOption;
    },
  ): FakeQuery;
  schema(name: string): FakeClient;
}

/**
 * A stand-in for the supabase-js client in unit tests. The handler answers each
 * request (`method`, `path`, `query`, `body`); the client records them in
 * `requests`. It covers `from`, `rpc`, `schema`, the common filters,
 * `.single()` and `.maybeSingle()` (a miss is PGRST116, as on a real server).
 * Pass it where a `SupabaseClient` is expected, with a cast in the test.
 *
 * Test tokens come from `signTestJwt` and `createTestSigner`.
 */
export function createFakeClient(handler: FakeHandler): FakeClient {
  const requests: FakeRequest[] = [];

  const build = (schemaName: string): FakeClient => {
    const query = (method: FakeRequest["method"], path: string): FakeQuery =>
      new FakeQuery(handler, requests, method, path, schemaName);

    const client: FakeClient = {
      requests,
      from: (table) => query("GET", `/${table}`),
      rpc: (name, args, options) =>
        query("POST", `/rpc/${name}`).withRpcArgs(args, options),
      schema: build,
    };

    return client;
  };

  return build("public");
}
