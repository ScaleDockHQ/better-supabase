import type { Operation } from "../ir/types.ts";
import type { FunctionMeta } from "../schema/types.ts";
import type { ErrorMapper } from "./errors.ts";
import type { EventCause } from "./event-cause.ts";
import type { Result } from "./result.ts";

export interface ExecuteContext {
  /** Already includes the call's `timeout`, when it has one. */
  readonly signal?: AbortSignal;
  readonly errorMappers: readonly ErrorMapper[];
  /**
   * The call's `retry` setting. PostgREST passes it to postgrest-js, which
   * retries idempotent requests on network errors, 503 and 520; executors
   * without retries ignore it.
   */
  readonly retry?: boolean;
  /**
   * The call's `fetch`. PostgREST sends this one request through it
   * (postgrest-js 2.119 or later); other executors ignore it.
   */
  readonly fetch?: typeof globalThis.fetch;
}

export interface ExecuteResult {
  /** Rows keyed by the aliases in the operation's selection. */
  readonly rows: readonly Record<string, unknown>[];
  readonly count: number | null;
  /**
   * `true` when `count` is the planner's estimate (a `planned` count, or an
   * `estimated` one past the threshold) and `false` when it is exact. Absent
   * for executors that don't know, and for results without a count mode.
   */
  readonly capped?: boolean;
}

/**
 * Runs IR operations. PostgREST (`postgrestExecutor`) and SQL
 * (`better-supabase/postgres`) are built in; any other backend can implement
 * this interface and prove it with `testExecutor` from
 * `better-supabase/testing`.
 */
export interface Executor {
  readonly name: string;
  /** Honors `SelectOp.source`. `db.$search` fails on executors without it. */
  readonly functionSources?: boolean;
  execute(
    op: Operation,
    context: ExecuteContext,
  ): Promise<Result<ExecuteResult>>;
  /** Calls a database function. Optional; `db.$rpc` fails without it. */
  rpc?(
    name: string,
    args: Readonly<Record<string, unknown>>,
    context: RpcContext,
  ): Promise<Result<unknown>>;
  /**
   * Runs several reads together, for `db.$many`: one transaction on a SQL
   * connection. Returns one result per operation, in order. Optional; without
   * it `db.$many` runs the operations in parallel.
   */
  batch?(
    ops: readonly Operation[],
    context: ExecuteContext,
  ): Promise<readonly Result<ExecuteResult>[]>;
  /**
   * Returns the database's plan for an operation without running it, for
   * `explainQueries`. Optional; `explainQueries` fails with `unsupported`
   * without it.
   */
  explain?(
    op: Operation,
    context: ExecuteContext,
    options: ExplainOptions,
  ): Promise<Result<unknown>>;
}

/**
 * Postgres `EXPLAIN` options. PostgREST serves plans only when
 * `db-plan-enabled` is on.
 */
export interface ExplainOptions {
  /**
   * Runs the query and reports actual times and row counts. Refused for writes,
   * because it would apply them.
   */
  readonly analyze?: boolean;
  readonly verbose?: boolean;
  readonly settings?: boolean;
  readonly buffers?: boolean;
  readonly wal?: boolean;
  /** `json` (the default) returns the parsed plan, `text` the plan as text. */
  readonly format?: "json" | "text";
}

export interface RpcContext extends ExecuteContext {
  readonly schema: string;
  /** The function is `stable`: send it as a GET, so read replicas can serve it. */
  readonly get?: boolean;
  readonly function?: FunctionMeta;
  /**
   * The result columns to select, by database name. Set when a column has a
   * codec, which reads it as text: a JSON number has already lost an `int8`
   * past 2^53 or a `numeric`'s digits.
   */
  readonly select?: readonly RpcColumn[];
  /**
   * What caused the call, for the outbox events it writes. PostgREST gets it in
   * headers, Postgres in transaction settings; other executors ignore it.
   */
  readonly cause?: EventCause;
}

/** One column of an `RpcContext.select` list. */
export interface RpcColumn {
  readonly column: string;
  readonly cast?: "text";
}
