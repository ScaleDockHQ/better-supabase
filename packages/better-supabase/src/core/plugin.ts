import type {
  MutationIntent,
  MutationKind,
  MutationOp,
  Operation,
} from "../ir/types.ts";
import type {
  AnyModels,
  SchemaMeta,
  TableFlags,
  TableMeta,
} from "../schema/types.ts";
import type { RequestMemo } from "./authorizer.ts";
import type { ErrorMapper } from "./errors.ts";
import type { EventCause } from "./event-cause.ts";
import type { Executor } from "./executor.ts";

/** Who is making the request. */
export interface Actor {
  readonly id: string;
  readonly kind: "user" | "service" | "anon";
  readonly role?: string;
  readonly email?: string;
  /** The admin acting as this user (the `act` claim's `sub`). */
  readonly impersonator?: string;
}

/**
 * Per-connection context. Server adapters fill it from the verified JWT;
 * plugins read it (`membershipsExtension()` reads `tenant`,
 * `createdByExtension()` reads `actor`).
 */
export interface RequestContext {
  readonly actor?: Actor;
  readonly tenant?: string;
  /**
   * Why the caller reads: the purpose the `providerReads()` plugin passes to a
   * provider's `readLogged` function, which refuses a purpose it does not list.
   * Set it per request (`$with({ purpose })`), never from client input without
   * checking it.
   */
  readonly purpose?: string;
  readonly claims?: Readonly<Record<string, unknown>>;
  /**
   * The server's request id (`ServerContext.requestId`): the `x-request-id`
   * header or a generated one. A client can send it, so it is for logs and
   * audit; share work within a request through `memo`.
   */
  readonly requestId?: string;
  /** The scope's memo, passed to the authorizer as `runtime.memo`. */
  readonly memo?: RequestMemo;
  /**
   * `sessionCacheKey` of the verified user session, passed to the authorizer as
   * `runtime.sessionKey`. Unset for API keys, anonymous callers and support
   * sessions.
   */
  readonly sessionKey?: string;
  /**
   * The approval id the client resumes with, read from the header in
   * `ServerOptions.approval`. Never part of the subject.
   */
  readonly approval?: string;
  /**
   * The event that caused this work, for the events it writes in turn (`$with({
   * tenant, cause })` in an automation's `clients`). The database takes it from
   * the service role only.
   */
  readonly cause?: EventCause | undefined;
  readonly [key: string]: unknown;
}

/** Plugin-specific per-call options (`withDeleted`, `hard`, ...). */
export type CallOptions = Readonly<Record<string, unknown>>;

export interface HookParams {
  readonly table: TableMeta;
  readonly schema: SchemaMeta;
  readonly context: RequestContext;
  readonly options: CallOptions;
  readonly now: () => Temporal.Instant;
  /**
   * The caller's `signal`, when it passed one. Hooks that do I/O should honor
   * it.
   */
  readonly signal?: AbortSignal;
}

export type { MutationIntent, MutationKind };

export interface MutationEvent {
  readonly table: TableMeta;
  /** The statement that ran. */
  readonly kind: MutationKind;
  /**
   * What the caller asked for; differs from `kind` when a plugin rewrote the
   * mutation.
   */
  readonly intent?: MutationIntent;
  /**
   * App-cased rows returned by the mutation. A copy: changing it never changes
   * the result.
   */
  readonly rows: readonly Readonly<Record<string, unknown>>[];
  /**
   * App-cased primary keys of the changed rows, when they are known: from the
   * returned rows, or from a `where` on the primary key when nothing is
   * returned (soft deletes, `returning: false`).
   */
  readonly keys?: readonly Readonly<Record<string, unknown>>[];
  /**
   * The tenant of the write: `context.tenant`, which `membershipsExtension()`
   * fills from the claims.
   */
  readonly tenant?: string;
  readonly context: RequestContext;
}

/** Runtime handle passed to `Plugin.repository`. */
export interface RepositoryApi {
  readonly table: TableMeta;
  readonly base: Readonly<Record<string, (...args: never[]) => unknown>>;
}

/**
 * Type-level repository extension, applied per table. Implement it as an
 * interface that reads `this['M']` and `this['T']`:
 *
 * ```ts
 * interface RestoreExtension extends RepositoryExtension {
 *   readonly methods: HasFlag<
 *     this["M"],
 *     this["T"],
 *     "softDelete"
 *   > extends true
 *     ? { restore(id: string): AsyncResult<unknown> }
 *     : unknown;
 * }
 * ```
 */
export interface RepositoryExtension {
  readonly M: AnyModels;
  readonly T: string;
  readonly methods: unknown;
  readonly findArgs: unknown;
  readonly deleteArgs: unknown;
}

/**
 * Applies the extensions in `E` to table `T`. `E` is a tuple of extensions (as
 * built by `use()`) or a single extension. Each is applied on its own because
 * indexing an intersection of `this`-typed interfaces overflows TS < 7.
 */
/** Default extension of plugins that add no repository types. */
export interface NoExtension extends RepositoryExtension {
  readonly "~none": true;
}

export type ApplyExtension<
  E,
  M extends AnyModels,
  T extends keyof M,
  K extends "methods" | "findArgs" | "deleteArgs",
> = E extends readonly [infer Head, ...infer Rest]
  ? ApplyOne<Head, M, T, K> & ApplyExtension<Rest, M, T, K>
  : ApplyOne<E, M, T, K>;

type ApplyOne<
  E,
  M extends AnyModels,
  T extends keyof M,
  K extends "methods" | "findArgs" | "deleteArgs",
> = E extends RepositoryExtension
  ? (E & { readonly M: M; readonly T: T })[K]
  : unknown;

/** True when table `T` has the flag set by codegen. */
export type HasFlag<M, T, F extends string> = M extends AnyModels
  ? T extends keyof M
    ? M[T]["Flags"] extends { readonly [K in F]: unknown }
      ? true
      : false
    : false
  : false;

/** A parameter a plugin adds to the operations of a table in the API spec. */
export interface DescribeParameter {
  readonly name: string;
  readonly in: "query" | "header" | "cookie";
  readonly required?: boolean;
  readonly description?: string;
  /** JSON Schema 2020-12. */
  readonly schema: Readonly<Record<string, unknown>>;
}

/**
 * What `Plugin.describe` can change in the API model `defineApi` builds. Every
 * method ignores tables and columns the API does not serve.
 */
export interface PluginDescribeApi {
  readonly schema: SchemaMeta;
  /** Prefix of generated `x-` fields, e.g. `x-better-supabase-`. */
  readonly extensionPrefix: string;
  /** The served tables, with the names of their operations and actions. */
  readonly resources: readonly {
    readonly table: TableMeta;
    readonly operations: readonly string[];
  }[];
  /** Adds a parameter to the table's operations, or to the named ones. */
  addParameter(
    table: string,
    parameter: DescribeParameter,
    operations?: readonly string[],
  ): void;
  /**
   * Marks a column `readOnly` in the table's schemas and drops it from the
   * required fields of request bodies. `description` is used when the column
   * has none.
   */
  markReadOnly(table: string, column: string, description?: string): void;
  /** Deep-merges JSON Schema fields into the column's schemas. */
  describeColumn(
    table: string,
    column: string,
    patch: Readonly<Record<string, unknown>>,
  ): void;
}

export const PLUGIN_API_VERSION = 1;

/** Plugin API v1. Every hook is optional. Hooks run in `use()` order. */
export interface Plugin<
  Name extends string = string,
  Ext extends RepositoryExtension = NoExtension,
> {
  readonly apiVersion: 1;
  readonly name: Name;
  /**
   * Hook order: `first`, then `pre`, then unmarked plugins, then `post`;
   * plugins at the same level keep `use()` order. `first` is for plugins that
   * check the query as the caller wrote it, before a `pre` plugin rewrites it
   * (`guards()`). Validation is `post` so it sees columns other plugins fill.
   */
  readonly enforce?: "first" | "pre" | "post";
  /**
   * The table flags whose tables this plugin's `transformQuery` filters
   * (`membershipsExtension()` declares `['tenant']`). Read sets warn when they
   * read such a table, because their generated SQL function runs without the
   * plugin. `[]` means the plugin only inspects queries. A plugin with
   * `transformQuery` that leaves this out is assumed to filter every table.
   */
  readonly scopes?: readonly (keyof TableFlags)[];
  /**
   * `context`: derive values from the connection's context once per `connect()`
   * and `$with()`, so `db.$context` carries them (`membershipsExtension()` adds
   * the tenant it resolved). Runs in hook order on the context the caller
   * passed. A throw is logged and leaves the context unchanged.
   */
  readonly context?: (
    context: RequestContext,
    args: { readonly schema: SchemaMeta },
  ) => RequestContext;
  /** `ir`: rewrite an operation before it runs (filters, defaults). */
  readonly transformQuery?: (op: Operation, args: HookParams) => Operation;
  /** `mutation`: rewrite a mutation or reject it by throwing a `DbException`. */
  readonly beforeMutation?: (
    op: MutationOp,
    args: HookParams,
  ) => MutationOp | Promise<MutationOp>;
  /** `mutation`: observe a finished mutation. Cannot change the result. */
  readonly afterMutation?: (event: MutationEvent) => void | Promise<void>;
  /** `execute`: wrap the executor for tracing, caching or retries. */
  readonly wrapExecutor?: (executor: Executor) => Executor;
  /** `errors`: map custom SQLSTATE or hint codes to `DbError`s. */
  readonly mapError?: ErrorMapper;
  /** `repository`: add methods to the repositories of matching tables. */
  readonly repository?: (
    api: RepositoryApi,
  ) => Readonly<Record<string, (...args: never[]) => unknown>> | undefined;
  /**
   * `spec`: describe what the plugin does to the served tables in the API model
   * (`defineApi`, `createOpenApi`): parameters it reads, columns it manages. A
   * throw is reported as `plugin-describe-failed`.
   */
  readonly describe?: (api: PluginDescribeApi) => void;
  /** Phantom carrying the repository extension type. */
  readonly "~ext"?: Ext;
}

// oxlint-disable-next-line typescript/no-explicit-any -- the extension type is invariant, so `unknown` would reject typed plugins
export type AnyPlugin = Plugin<string, any>;

/** The plugin's repository extension; `unknown` for plugins that add none. */
export type ExtensionOf<P> =
  P extends Plugin<string, infer E>
    ? E extends NoExtension
      ? unknown
      : E
    : never;

/** `E` with extension `X` appended, as a tuple. */
export type WithExtension<E, X> = unknown extends X
  ? E
  : E extends readonly unknown[]
    ? readonly [...E, X]
    : unknown extends E
      ? readonly [X]
      : readonly [E, X];

/**
 * The extensions of a plugin list, as `.use()` collects them one by one: the
 * type `gen` gives the schema of the blocks' extensions.
 */
export type ExtensionsOf<
  L extends readonly AnyPlugin[],
  E = unknown,
> = L extends readonly [infer Head, ...infer Rest extends readonly AnyPlugin[]]
  ? ExtensionsOf<Rest, WithExtension<E, ExtensionOf<Head>>>
  : E;

const RANK = { first: 0, pre: 1, normal: 2, post: 3 } as const;

function rankOf(plugin: AnyPlugin): number {
  return RANK[plugin.enforce ?? "normal"];
}

/**
 * Plugins in hook order: `first`, `pre`, unmarked, then `post`, each level in
 * `use()` order.
 */
export function orderPlugins(plugins: readonly AnyPlugin[]): AnyPlugin[] {
  return plugins
    .map((plugin, index) => ({ plugin, index }))
    .toSorted(
      (a, b) => rankOf(a.plugin) - rankOf(b.plugin) || a.index - b.index,
    )
    .map(({ plugin }) => plugin);
}

/** Identity helper that fixes `apiVersion` and infers the plugin types. */
export function definePlugin<
  const Name extends string,
  Ext extends RepositoryExtension = NoExtension,
>(
  plugin: Omit<Plugin<Name, Ext>, "apiVersion"> & { readonly apiVersion?: 1 },
): Plugin<Name, Ext> {
  return { ...plugin, apiVersion: 1 };
}

/**
 * A symbol key, so JSON, claims and spread request data can't set it, while
 * `$with` copies it to the derived context.
 */
const ALL_TENANTS: unique symbol = Symbol("better-supabase.allTenants");

/**
 * `context`, marked so `membershipsExtension()` and tenant buckets skip their
 * tenant scope.
 */
export function allTenantsContext(context: RequestContext): RequestContext {
  return { ...context, [ALL_TENANTS]: true };
}

export function spansAllTenants(context: RequestContext): boolean {
  return Object.hasOwn(context, ALL_TENANTS);
}
