import type {
  PostgrestCompileOptions,
  PostgrestPlan,
} from "../compile/postgrest.ts";
import type { FunctionSource, MutationOp, Operation } from "../ir/types.ts";
import type { DbError, RawDbError } from "./errors.ts";
import type {
  ExecuteContext,
  ExecuteResult,
  Executor,
  ExplainOptions,
} from "./executor.ts";
import type { Result } from "./result.ts";

import { compilePostgrest } from "../compile/postgrest.ts";
import { invalidRequest } from "../ir/build.ts";
import { encodeArguments } from "../ir/wire.ts";
import { dbError, mapDbError, withMaxAffected } from "./errors.ts";
import { chunkRead, queryLength, tooLong } from "./in-chunks.ts";
import { err, ok, toDbError } from "./result.ts";
import { deadline, isTimeout } from "./timeout.ts";

interface PostgrestResponseLike {
  readonly data: unknown;
  readonly error: RawDbError | null;
  readonly count?: number | null;
  readonly status?: number;
}

/** The subset of the postgrest-js builder the executor calls. */
interface BuilderLike extends PromiseLike<PostgrestResponseLike> {
  select(
    columns?: string,
    options?: { count?: string; head?: boolean },
  ): BuilderLike;
  insert(
    values: unknown,
    options?: { defaultToNull?: boolean; count?: string },
  ): BuilderLike;
  upsert(
    values: unknown,
    options?: {
      onConflict?: string;
      ignoreDuplicates?: boolean;
      defaultToNull?: boolean;
      count?: string;
    },
  ): BuilderLike;
  update(values: unknown, options?: { count?: string }): BuilderLike;
  delete(options?: { count?: string }): BuilderLike;
  filter(column: string, operator: string, value: unknown): BuilderLike;
  or(filters: string, options?: { referencedTable?: string }): BuilderLike;
  order(
    column: string,
    options?: {
      ascending?: boolean;
      nullsFirst?: boolean;
      referencedTable?: string;
    },
  ): BuilderLike;
  limit(count: number, options?: { referencedTable?: string }): BuilderLike;
  range(from: number, to: number): BuilderLike;
  single(): BuilderLike;
  maybeSingle(): BuilderLike;
  abortSignal(signal: AbortSignal): BuilderLike;
  /** Postgrest-js 2.x: `Prefer: handling=strict, max-affected=<rows>`. */
  maxAffected?(rows: number): BuilderLike;
  /** Postgrest-js 2.x: retries idempotent requests on network errors, 503 and 520. */
  retry?(enabled: boolean): BuilderLike;
  /** The request URL postgrest-js builds; filters and `select` write to it. */
  readonly url?: unknown;
  /** Postgrest-js 2.x: asks for the plan instead of the rows. */
  explain?(options: {
    analyze?: boolean;
    verbose?: boolean;
    settings?: boolean;
    buffers?: boolean;
    wal?: boolean;
    format?: "json" | "text";
  }): BuilderLike;
}

/**
 * Anything with `schema(name).from(table)` or `from(table)`: a supabase-js
 * `SupabaseClient` or a bare `PostgrestClient`.
 */
export interface PostgrestClientLike {
  // Parameters are `never` so generically typed clients (`SupabaseClient<Database>`) match.
  from(relation: never): unknown;
  schema?(schema: never): unknown;
  rpc?(fn: never, args?: never): unknown;
}

/** Postgrest-js 2.119 `from()` options; older releases ignore them. */
interface FromOptions {
  readonly fetch?: typeof globalThis.fetch;
}

interface ScopedClient {
  from(relation: string, options?: FromOptions): unknown;
  rpc?(
    fn: string,
    args?: object,
    options?: { get?: boolean; count?: string; head?: boolean },
  ): unknown;
}

interface LooseClient extends ScopedClient {
  schema?(schema: string): ScopedClient;
}

function scope(client: PostgrestClientLike, schema: string): ScopedClient {
  // SAFETY: PostgrestClientLike is structural; every supported client has
  // from() and may have schema() and rpc().
  // oxlint-disable-next-line anti-slop/no-chained-type-assertions -- PostgrestClientLike is structural and `schema()` is optional at runtime.
  const loose = client as unknown as LooseClient;

  if (schema === "public" || !loose.schema) {
    return loose;
  }

  let schemas = scopedClients.get(client);

  if (!schemas) {
    schemas = new Map();
    scopedClients.set(client, schemas);
  }

  let scoped = schemas.get(schema);

  if (!scoped) {
    scoped = loose.schema(schema);
    schemas.set(schema, scoped);
  }

  return scoped;
}

/**
 * `schema()` builds a new client on every call; one per client and schema is
 * enough.
 */
const scopedClients = new WeakMap<object, Map<string, ScopedClient>>();

function fromTable(
  client: PostgrestClientLike,
  schema: string,
  table: string,
  fetch: typeof globalThis.fetch | undefined,
): BuilderLike {
  const scoped = scope(client, schema);

  // SAFETY: from() on a supabase-js or postgrest-js client returns a query
  // builder with these methods.
  return (
    fetch === undefined ? scoped.from(table) : scoped.from(table, { fetch })
  ) as BuilderLike;
}

/**
 * A POST to the function: arguments such as query vectors are too long for a
 * URL.
 */
function fromFunction(
  client: PostgrestClientLike,
  source: FunctionSource,
  options: { count?: string; head?: boolean },
): BuilderLike {
  const scoped = scope(client, source.schema);

  if (!scoped.rpc) {
    throw new TypeError(
      `better-supabase: the client has no rpc(), needed to read from ${source.name}`,
    );
  }

  // SAFETY: rpc() on a supabase-js or postgrest-js client returns a filter
  // builder with these methods.
  return scoped.rpc(source.name, source.args, options) as BuilderLike;
}

function applyFilters(builder: BuilderLike, plan: PostgrestPlan): BuilderLike {
  let query = builder;

  for (const filter of plan.filters) {
    query =
      filter.kind === "filter"
        ? query.filter(filter.path, filter.operator, filter.value)
        : query.or(
            filter.expression,
            filter.referencedTable
              ? { referencedTable: filter.referencedTable }
              : {},
          );
  }

  return query;
}

function applyOrderAndLimits(
  builder: BuilderLike,
  plan: PostgrestPlan,
): BuilderLike {
  let query = builder;

  for (const order of plan.orders) {
    const options: {
      ascending: boolean;
      nullsFirst?: boolean;
      referencedTable?: string;
    } = { ascending: order.ascending };

    if (order.nullsFirst !== undefined) {
      options.nullsFirst = order.nullsFirst;
    }

    if (order.referencedTable) {
      options.referencedTable = order.referencedTable;
    }

    query = query.order(order.column, options);
  }

  for (const limit of plan.limits) {
    query = query.limit(
      limit.count,
      limit.referencedTable ? { referencedTable: limit.referencedTable } : {},
    );
  }

  if (plan.range) {
    query = query.range(plan.range.from, plan.range.to);
  }

  return query;
}

/**
 * A mutation without `returning` reports its row count, `exact` unless the op
 * says otherwise.
 */
function countOf(op: MutationOp, plan: PostgrestPlan): { count?: string } {
  return plan.select === undefined ? { count: op.count ?? "exact" } : {};
}

function bounded(
  query: BuilderLike,
  op: MutationOp,
  plan: PostgrestPlan,
): BuilderLike {
  if (plan.maxAffected === undefined) {
    return query;
  }

  if (!query.maxAffected) {
    invalidRequest(
      '"maxAffected" needs @supabase/postgrest-js 2 or later',
      op.table.key,
    );
  }

  return query.maxAffected(plan.maxAffected);
}

/**
 * `builder.select(columns, options)` without postgrest-js's per-character
 * whitespace cleaning, which costs about 140 us for a 6,600-character generated
 * list: a list with no whitespace is already clean, so it goes on the URL as it
 * is. A list with whitespace, or a builder without a URL, takes the plain
 * path.
 *
 * Workaround: postgrest-js's `select()` strips whitespace with a split, a regex
 * test and a join per character. Drop this once postgrest-js skips the cleaning
 * for a list without whitespace.
 */
function selectColumns(
  builder: BuilderLike,
  columns: string | undefined,
  options?: { count?: string; head?: boolean },
): BuilderLike {
  if (columns === undefined || /\s/.test(columns)) {
    return builder.select(columns, options);
  }

  const selected = builder.select("*", options);

  if (!(selected.url instanceof URL)) {
    return builder.select(columns, options);
  }

  selected.url.searchParams.set("select", columns);

  return selected;
}

function build(
  client: PostgrestClientLike,
  op: Operation,
  plan: PostgrestPlan,
  fetch?: typeof globalThis.fetch,
): BuilderLike {
  const base = fromTable(client, op.table.schema, op.table.name, fetch);

  switch (op.kind) {
    case "select": {
      const options: { count?: string; head?: boolean } = {};

      if (op.count) {
        options.count = op.count;
      }

      if (op.head) {
        options.head = true;
      }

      // rpc() takes no per-request options, so a function source reads
      // through the client's fetch. Workaround for supabase/supabase-js#2967:
      // pass `fetch` to rpc() once it takes one.
      const selected = op.source
        ? selectColumns(fromFunction(client, op.source, options), plan.select)
        : selectColumns(base, plan.select, options);

      let query = applyOrderAndLimits(applyFilters(selected, plan), plan);

      if (op.single === "one") {
        query = query.single();
      }

      if (op.single === "maybe") {
        query = query.maybeSingle();
      }

      return query;
    }

    case "insert": {
      const rows = op.rows.length === 1 ? op.rows[0] : op.rows;
      const count = countOf(op, plan);

      let query = op.onConflict
        ? base.upsert(rows, {
            onConflict: op.onConflict.columns.join(","),
            ignoreDuplicates: op.onConflict.action === "ignore",
            defaultToNull: op.defaultToNull,
            ...count,
          })
        : base.insert(rows, { defaultToNull: op.defaultToNull, ...count });

      if (plan.select !== undefined) {
        query = selectColumns(query, plan.select);
      }

      return query;
    }

    case "update": {
      let query = applyFilters(base.update(op.set, countOf(op, plan)), plan);

      if (plan.select !== undefined) {
        query = selectColumns(query, plan.select);
      }

      return bounded(query, op, plan);
    }

    case "delete": {
      let query = applyFilters(base.delete(countOf(op, plan)), plan);

      if (plan.select !== undefined) {
        query = selectColumns(query, plan.select);
      }

      return bounded(query, op, plan);
    }

    default: {
      const exhaustive: never = op;

      return exhaustive;
    }
  }
}

/**
 * Whether a select's count is the planner's estimate. PostgREST counts an
 * `estimated` request exactly up to `maxRows` (the project's `db-max-rows`,
 * 1000 on Supabase unless config says otherwise) and estimates past it, without
 * saying which; a `planned` count always estimates.
 */
function cappedOf(
  op: Operation,
  count: number | null,
  maxRows: number,
): { capped?: boolean } {
  if (op.kind !== "select" || count === null) {
    return {};
  }

  if (op.count === "planned") {
    return { capped: true };
  }

  return op.count === "estimated" ? { capped: count > maxRows } : {};
}

function rowsOf(data: unknown): readonly Record<string, unknown>[] {
  if (data === null || data === undefined) {
    return [];
  }

  if (Array.isArray(data)) {
    // SAFETY: PostgREST returns a list of row objects for a multi-row query.
    return data as Record<string, unknown>[];
  }

  // SAFETY: PostgREST returns one row object for a single-row query.
  return [data as Record<string, unknown>];
}

const ONLY_ROWS = /there are only (\d+) rows/;

/**
 * PostgREST answers a counted read whose offset is past the last row with 416
 * (`PGRST103`); the SQL executor returns no rows and the total.
 */
function pastLastRow(op: Operation, error: RawDbError): number | undefined {
  if (op.kind !== "select" || !op.count || error.code !== "PGRST103") {
    return undefined;
  }

  const match = ONLY_ROWS.exec(error.details ?? "");

  return match ? Number(match[1]) : undefined;
}

/**
 * `timeout` when the caller's signal came from `AbortSignal.timeout()`, else
 * `aborted`.
 */
function abortedBy(signal: AbortSignal | undefined): DbError {
  const reason: unknown = signal?.reason;

  return typeof reason === "object" &&
    reason !== null &&
    "name" in reason &&
    reason.name === "TimeoutError"
    ? dbError("timeout", "The request timed out", { code: "TimeoutError" })
    : dbError("aborted", "The request was aborted");
}

/**
 * Applies the signal, and `retry` to reads only. Postgrest-js retries GET and
 * HEAD alone already; leaving writes out keeps that true for any client.
 */
function tune(
  builder: BuilderLike,
  signal: AbortSignal | undefined,
  retry: boolean | undefined,
  read: boolean,
): BuilderLike {
  let query = builder;

  if (signal) {
    query = query.abortSignal(signal);
  }

  if (read && retry !== undefined && query.retry) {
    query = query.retry(retry);
  }

  return query;
}

const timedOut = (ms: number): DbError =>
  dbError("timeout", `The request timed out after ${ms} ms`);

export interface PostgrestExecutorOptions extends PostgrestCompileOptions {
  /**
   * The longest query string a read may send, in characters. A longer read is
   * split along its longest `in` list into reads that fit, or fails with
   * `invalid_request` when it can't be split. Defaults to 6000, below the 8 KB
   * request line the Supabase API gateway and common proxies accept, or to the
   * client's `db.urlLengthLimit` when that is lower.
   */
  readonly urlLengthLimit?: number;
  /**
   * Aborts each request after this many milliseconds with a `timeout` error. A
   * call's own `timeout` replaces it. Off by default.
   */
  readonly timeout?: number;
  /**
   * Postgrest-js retries of idempotent requests (GET and HEAD) on network
   * errors, 503 and 520. A call's own `retry` replaces it. Defaults to the
   * client's setting, which is on.
   */
  readonly retry?: boolean;
  /**
   * When set, `rpc()` fails with an `unsupported` error carrying this message
   * and sends no request: the backend has no database functions (Supabase Lite
   * on SQLite).
   */
  readonly rpcUnavailable?: string;
  /**
   * PostgREST's `db-max-rows`. An `estimated` count at or below this is exact;
   * above it, `capped` is true. Defaults to 1000, Supabase's setting.
   */
  readonly maxRows?: number;
  /**
   * The most requests this executor has in flight at once; later requests wait
   * for a free slot. Use it to keep one request context (a server render, a
   * job) from taking more than its share of the PostgREST pool. Off by
   * default.
   */
  readonly concurrency?: number;
  /**
   * The base wait, in milliseconds, before a read is sent once more after
   * PostgREST answered it with `PGRST003` (no pool connection free in time,
   * HTTP 504), or with 503 from a client that does not retry itself. The wait
   * is this plus a random share of it, so readers that failed together do not
   * return together. Writes are never sent twice. `retry: false` turns it off.
   * Defaults to 100.
   */
  readonly readRetryDelayMs?: number;
}

const DEFAULT_URL_LENGTH_LIMIT = 6000;
const DEFAULT_READ_RETRY_DELAY_MS = 100;

/** A counting semaphore: `run` waits for one of `size` slots. */
function limiter(
  size: number | undefined,
): <T>(task: () => Promise<T>) => Promise<T> {
  if (size === undefined || !Number.isFinite(size) || size < 1) {
    return (task) => task();
  }

  let active = 0;
  const waiting: (() => void)[] = [];

  return async (task) => {
    if (active >= size) {
      await new Promise<void>((resolve) => {
        waiting.push(resolve);
      });
    } else {
      active += 1;
    }

    try {
      return await task();
    } finally {
      const next = waiting.shift();

      if (next) {
        next();
      } else {
        active -= 1;
      }
    }
  };
}

/**
 * Whether a read that failed this way may be sent once more: the pool had no
 * free connection in time (`PGRST003`), or the service was unavailable (503)
 * and the builder has no retry of its own. postgrest-js already retries 503 and
 * 520 on GET and HEAD, and never retries `PGRST003` (504).
 */
function transient(
  error: RawDbError,
  status: number | undefined,
  selfRetrying: boolean,
): boolean {
  return error.code === "PGRST003" || (status === 503 && !selfRetrying);
}

/** Waits `ms`, or less when `signal` aborts first. */
function pause(ms: number, signal: AbortSignal | undefined): Promise<void> {
  return new Promise((resolve) => {
    if (ms <= 0 || signal?.aborted) {
      resolve();

      return;
    }

    const done = (): void => {
      clearTimeout(timer);
      signal?.removeEventListener("abort", done);
      resolve();
    };

    const timer = setTimeout(done, ms);
    signal?.addEventListener("abort", done, { once: true });
  });
}

const PLANS_OFF_HINT =
  "PostgREST serves plans only with db-plan-enabled on. On a development database, run `alter role authenticator set pgrst.db_plan_enabled to 'true'; notify pgrst, 'reload config';`.";

/**
 * `urlLengthLimit` on a bare `PostgrestClient`, or on supabase-js's `rest`
 * client. Workaround for supabase/supabase-js#2947: read the public getter once
 * postgrest-js and supabase-js expose one.
 */
function clientUrlLengthLimit(client: PostgrestClientLike): number | undefined {
  // SAFETY: both fields are read only after a typeof check.
  const loose = client as {
    readonly urlLengthLimit?: unknown;
    readonly rest?: { readonly urlLengthLimit?: unknown };
  };

  const limit = loose.urlLengthLimit ?? loose.rest?.urlLengthLimit;

  return typeof limit === "number" && limit > 0 ? limit : undefined;
}

/**
 * The query-string budget for one read: the option, else the lower of 6000 and
 * the client's limit.
 */
export function resolveUrlLengthLimit(
  client: PostgrestClientLike,
  options: Pick<PostgrestExecutorOptions, "urlLengthLimit">,
): number {
  const explicit = options.urlLengthLimit;

  if (explicit !== undefined) {
    return explicit;
  }

  const fromClient = clientUrlLengthLimit(client);

  return fromClient === undefined
    ? DEFAULT_URL_LENGTH_LIMIT
    : Math.min(fromClient, DEFAULT_URL_LENGTH_LIMIT);
}

/** Chunks of a split read in flight at once. */
const CHUNK_CONCURRENCY = 4;

/** Executes IR operations through a supabase-js client. */
export function postgrestExecutor(
  client: PostgrestClientLike,
  options: PostgrestExecutorOptions = {},
): Executor {
  const urlLengthLimit = resolveUrlLengthLimit(client, options);

  const compileOptions: PostgrestCompileOptions =
    options.postgrestVersion === undefined
      ? {}
      : { postgrestVersion: options.postgrestVersion };

  const timeout = isTimeout(options.timeout) ? options.timeout : undefined;
  const maxRows = options.maxRows ?? 1000;
  const slot = limiter(options.concurrency);
  const retryBase = options.readRetryDelayMs ?? DEFAULT_READ_RETRY_DELAY_MS;

  /** Sends `attempt` once more after a transient failure of a read. */
  const once = async (
    attempt: () => PromiseLike<PostgrestResponseLike>,
    read: boolean,
    retry: boolean | undefined,
    selfRetrying: boolean,
    signal: AbortSignal | undefined,
  ): Promise<PostgrestResponseLike> => {
    const first = await slot(async () => attempt());

    if (
      !read ||
      retry === false ||
      !first.error ||
      !transient(first.error, first.status, selfRetrying) ||
      signal?.aborted
    ) {
      return first;
    }

    await pause(retryBase + Math.random() * retryBase, signal);

    return signal?.aborted ? first : slot(async () => attempt());
  };

  const execute = async (
    op: Operation,
    context: ExecuteContext,
  ): Promise<Result<ExecuteResult>> => {
    let plan: PostgrestPlan;

    try {
      plan = compilePostgrest(op, compileOptions);
    } catch (cause) {
      return err(toDbError(cause));
    }

    if (plan.never) {
      return ok({ rows: [], count: 0 });
    }

    if (context.signal?.aborted) {
      return err(abortedBy(context.signal));
    }

    const length = queryLength(plan);

    if (op.kind !== "select" && length > urlLengthLimit) {
      return err(
        tooLong(
          op,
          length,
          urlLengthLimit,
          "a write can't be split into several requests",
        ),
      );
    }

    if (op.kind === "select" && length > urlLengthLimit) {
      const chunked = chunkRead(op, plan, urlLengthLimit);

      if (!("ops" in chunked)) {
        return err(chunked);
      }

      const results: Result<ExecuteResult>[] = [];
      let next = 0;

      const lane = async (): Promise<void> => {
        while (next < chunked.ops.length) {
          const index = next;
          next += 1;
          const chunk = chunked.ops[index]!;
          const chunkPlan = chunked.plans?.[index];

          const result = await (chunkPlan
            ? run(chunk, chunkPlan, context)
            : send(chunk, context));

          results[index] = result;

          if (!result.ok) {
            next = chunked.ops.length;
          }
        }
      };

      await Promise.all(
        Array.from(
          { length: Math.min(CHUNK_CONCURRENCY, chunked.ops.length) },
          lane,
        ),
      );
      const rows: Record<string, unknown>[] = [];

      for (const result of results) {
        if (!result.ok) {
          return result;
        }

        for (const row of result.data.rows) {
          rows.push(row);
        }
      }

      return ok({
        // oxlint-disable-next-line unicorn/no-array-sort -- `ChunkedRead.sort` is a callback, not `Array#sort`.
        rows: chunked.sort ? chunked.sort(rows) : rows,
        count: null,
      });
    }

    return run(op, plan, context);
  };

  const send = (
    op: Operation,
    context: ExecuteContext,
  ): Promise<Result<ExecuteResult>> => {
    let plan: PostgrestPlan;

    try {
      plan = compilePostgrest(op, compileOptions);
    } catch (cause) {
      return Promise.resolve(err(toDbError(cause)));
    }

    return plan.never
      ? Promise.resolve(ok({ rows: [], count: 0 }))
      : run(op, plan, context);
  };

  const run = async (
    op: Operation,
    plan: PostgrestPlan,
    context: ExecuteContext,
  ): Promise<Result<ExecuteResult>> => {
    let first: BuilderLike | undefined;

    try {
      first = build(client, op, plan, context.fetch);
    } catch (cause) {
      return err(toDbError(cause));
    }

    const limit = deadline(context.signal, timeout);
    const retry = context.retry ?? options.retry;
    const read = op.kind === "select";
    const selfRetrying = typeof first.retry === "function";

    try {
      const response = await once(
        () => {
          // The retry builds the request again rather than resending a
          // builder that already ran.
          const built = first ?? build(client, op, plan, context.fetch);
          first = undefined;

          return tune(built, limit.signal, retry, read);
        },
        read,
        retry,
        selfRetrying,
        limit.signal,
      );

      if (response.error) {
        if (limit.timedOut() && timeout !== undefined) {
          return err(timedOut(timeout));
        }

        if (limit.signal?.aborted) {
          return err(abortedBy(context.signal));
        }

        const total = pastLastRow(op, response.error);

        if (total !== undefined) {
          return ok({ rows: [], count: total });
        }

        return err(
          withMaxAffected(
            mapDbError(response.error, context.errorMappers),
            plan.maxAffected,
          ),
        );
      }

      return ok({
        rows: rowsOf(response.data),
        count: response.count ?? null,
        ...cappedOf(op, response.count ?? null, maxRows),
      });
    } finally {
      limit.clear();
    }
  };

  const explain = async (
    op: Operation,
    context: ExecuteContext,
    explainOptions: ExplainOptions,
  ): Promise<Result<unknown>> => {
    if (explainOptions.analyze === true && op.kind !== "select") {
      return err(
        dbError(
          "invalid_request",
          `"analyze" runs the ${op.kind} it explains, so it is only allowed on reads`,
          { table: op.table.key },
        ),
      );
    }

    let plan: PostgrestPlan;
    let query: BuilderLike;

    try {
      plan = compilePostgrest(op, compileOptions);

      if (plan.never) {
        return ok(null);
      }

      // A HEAD request carries no body, so a counted head read asks with GET.
      query = build(
        client,
        op.kind === "select" && op.head ? { ...op, head: false } : op,
        plan,
        context.fetch,
      );
    } catch (cause) {
      return err(toDbError(cause));
    }

    const length = queryLength(plan);

    if (length > urlLengthLimit) {
      return err(tooLong(op, length, urlLengthLimit, "a plan is one request"));
    }

    if (!query.explain) {
      return err(
        dbError(
          "unsupported",
          "explainQueries needs @supabase/postgrest-js 2 or later",
        ),
      );
    }

    const limit = deadline(context.signal, timeout);

    try {
      const explained = query.explain({
        ...explainOptions,
        format: explainOptions.format ?? "json",
      });

      const response = await slot(async () =>
        tune(explained, limit.signal, context.retry ?? options.retry, true),
      );

      if (response.error) {
        if (limit.timedOut() && timeout !== undefined) {
          return err(timedOut(timeout));
        }

        if (limit.signal?.aborted) {
          return err(abortedBy(context.signal));
        }

        const mapped = mapDbError(response.error, context.errorMappers);

        return err(
          response.error.code === "PGRST107"
            ? { ...mapped, hint: PLANS_OFF_HINT }
            : mapped,
        );
      }

      return ok(response.data);
    } finally {
      limit.clear();
    }
  };

  return {
    name: "postgrest",
    functionSources: true,
    execute,
    explain,
    async rpc(name, args, context): Promise<Result<unknown>> {
      if (options.rpcUnavailable !== undefined) {
        return err(
          dbError("unsupported", options.rpcUnavailable, {
            code: "RPC_UNAVAILABLE",
            details: `rpc("${name}")`,
          }),
        );
      }

      const scoped = scope(client, context.schema);

      if (!scoped.rpc) {
        return err(toDbError(new Error("The client does not support rpc()")));
      }

      if (context.signal?.aborted) {
        return err(abortedBy(context.signal));
      }

      const encoded = encodeArguments(args);

      // The call's `fetch` does not reach rpc(), which has no per-request
      // options (supabase/supabase-js#2967).

      const columns = context.select
        ?.map(({ column, cast }) => (cast ? `${column}::${cast}` : column))
        .join(",");

      const rpc = scoped.rpc.bind(scoped);

      const make = (): BuilderLike => {
        // SAFETY: rpc() on a supabase-js or postgrest-js client returns a
        // filter builder with these methods.
        const called = (
          context.get
            ? rpc(name, queryArgs(encoded), { get: true })
            : rpc(name, encoded)
        ) as BuilderLike;

        return columns === undefined ? called : called.select(columns);
      };

      const built = make();
      const limit = deadline(context.signal, timeout);

      try {
        const retry = context.retry ?? options.retry;
        const read = context.get === true;
        let pending: BuilderLike | undefined = built;

        const response = await once(
          () => {
            // The retry builds the call again rather than resending a builder
            // that already ran.
            const query = pending ?? make();
            pending = undefined;

            return tune(query, limit.signal, retry, read);
          },
          read,
          retry,
          typeof built.retry === "function",
          limit.signal,
        );

        if (response.error) {
          if (limit.timedOut() && timeout !== undefined) {
            return err(timedOut(timeout));
          }

          if (limit.signal?.aborted) {
            return err(abortedBy(context.signal));
          }

          return err(mapDbError(response.error, context.errorMappers));
        }

        return ok(response.data);
      } finally {
        limit.clear();
      }
    },
  };
}

/**
 * GET arguments travel in the query string, where supabase-js would print an
 * object as `[object Object]`; json and jsonb parameters take it as JSON.
 * `args` are already in wire form (`encodeArguments`), so Temporal values and
 * `Date`s arrive as ISO text and are not quoted a second time, where
 * postgrest-js would send a `Date` as `Date.toString()`.
 *
 * Workaround for supabase/supabase-js#2895 and #2823: drop the object case once
 * postgrest-js serializes GET arguments itself.
 */
function queryArgs(
  args: Readonly<Record<string, unknown>>,
): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(args).map(([key, value]) => [
      key,
      typeof value === "object" && value !== null && !Array.isArray(value)
        ? JSON.stringify(value)
        : value,
    ]),
  );
}

/** The compiled plan for an operation; useful for debugging and tests. */
export function explainPostgrest(
  op: Operation,
  options?: PostgrestCompileOptions,
): PostgrestPlan {
  return compilePostgrest(op, options);
}
