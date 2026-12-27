import type { ConnectOptions } from "../core/define-types.ts";
import type { BetterSupabase } from "../core/define.ts";
import type { Executor } from "../core/executor.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { PostgrestClientLike } from "../core/postgrest-executor.ts";
import type { Db } from "../core/repository-types.ts";
import type { AsyncResult } from "../core/result.ts";
import type { SqlClient } from "../postgres/executor.ts";
import type {
  BetterPostgres,
  SessionOptions,
  SqlClaims,
} from "../postgres/pool.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { Connection } from "./run.ts";
import type { PostgresDb } from "./types.ts";

import { userContext } from "../auth/impersonation.ts";
import { cloneValue } from "../core/clone.ts";
import { provideConnectionRuntime } from "../core/define-runtime-full.ts";
import { rewrapDb, runnerOf } from "../core/define-runtime.ts";
import { DbException, dbError } from "../core/errors.ts";
import { AsyncResult as Results } from "../core/result.ts";
import { postgresExecutor } from "../postgres/executor.ts";
import { SqlBuilderRuntime } from "./query.ts";
import { runTransaction } from "./run.ts";

provideConnectionRuntime();

/** What a role is bound with, on either transport. */
export interface BindOptions extends Pick<ConnectOptions, "stats" | "storage"> {
  /** The tenant the plugins scope to, when the claims don't carry it. */
  readonly tenant?: string;
  /** More request context for the plugins. The actor and claims stay the role's. */
  readonly context?: RequestContext;
}

export interface PostgresBindOptions extends BindOptions {
  /** Transaction-local settings, a statement timeout or `readOnly`. */
  readonly session?: SessionOptions;
}

export interface RestBindOptions
  extends BindOptions, Pick<ConnectOptions, "timeout" | "retry"> {}

/** Who a Supabase client has to authenticate as. */
export type RoleBinding =
  | { readonly role: "anon"; readonly claims?: SqlClaims }
  | { readonly role: "authenticated"; readonly claims: SqlClaims }
  | { readonly role: "service_role" };

/**
 * A database without a role. It has no way to run a query: `as`, `asAnon` and
 * `asService` return the db that has.
 */
export interface BetterDatabase<
  Bound,
  Options extends BindOptions = BindOptions,
> {
  /**
   * The db as the user in `claims`. They must come from a token you verified:
   * the database trusts them, so whoever writes the claims is that user. Only
   * the roles `authenticated` and `anon` can be bound.
   */
  as(claims: SqlClaims, options?: Options): Bound;
  /** The db as a visitor who is not signed in. */
  asAnon(options?: Options): Bound;
  /**
   * The db as the service, which bypasses RLS. Over Postgres it is the role of
   * the connection string.
   */
  asService(options?: Options): Bound;
}

/** Everything: repositories, `$sql`, streams and `$transaction`. */
export type PostgresDatabase<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  B = unknown,
> = BetterDatabase<PostgresDb<M, F, E, B>, PostgresBindOptions>;

/** The repositories; PostgREST has no SQL and no transactions. */
export type RestDatabase<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  B = unknown,
> = BetterDatabase<Db<M, F, E, C, B>, RestBindOptions>;

/** Direct Postgres as the transport. */
export interface PostgresTransport {
  readonly postgres: Pick<BetterPostgres, "admin" | "asUser" | "transaction">;
  readonly client?: never;
}

/** PostgREST as the transport. */
export interface RestTransport<Client extends PostgrestClientLike> {
  /**
   * A Supabase client that authenticates as exactly this binding: the anon key,
   * the user's token, or the service key.
   */
  readonly client: (binding: RoleBinding) => Client;
  readonly postgres?: never;
}

type AnyDb = Record<string, unknown>;

type BoundRole = "anon" | "authenticated";

function roleOf(claims: SqlClaims): BoundRole {
  // oxlint-disable-next-line typescript/no-unnecessary-condition -- a caller from JavaScript can pass anything.
  if (typeof claims !== "object" || claims === null) {
    throw new TypeError(
      "database.as() needs the verified claims of a user; use asAnon() or asService() for the other roles",
    );
  }

  const role = claims.role ?? (claims.sub ? "authenticated" : "anon");

  if (role !== "authenticated" && role !== "anon") {
    throw new TypeError(
      `database.as() can't bind the role "${role}": only "authenticated" and "anon" come from claims. Use asService() for service work.`,
    );
  }

  return role;
}

const ANON: RequestContext = {
  actor: { id: "anon", kind: "anon", role: "anon" },
  claims: { role: "anon" },
};

const SERVICE: RequestContext = {
  actor: { id: "service", kind: "service", role: "service_role" },
  claims: { role: "service_role" },
};

function contextOf(
  own: RequestContext,
  { tenant, context }: BindOptions,
): RequestContext {
  return { ...context, ...(tenant === undefined ? {} : { tenant }), ...own };
}

function connectOptions(
  { stats, storage, timeout, retry }: RestBindOptions,
  service: boolean,
): ConnectOptions {
  return {
    ...(stats === undefined ? {} : { stats }),
    ...(storage === undefined ? {} : { storage }),
    ...(timeout === undefined ? {} : { timeout }),
    ...(retry === undefined ? {} : { retry }),
    ...(service ? { admin: true } : {}),
  };
}

type AnyDefinition = BetterSupabase;

type Transport = PostgresTransport | RestTransport<PostgrestClientLike>;

/**
 * Adds `$sql`, `$transaction` and the streams to a db connected to `client`,
 * and to the dbs made from it.
 */
function withPostgres(
  db: AnyDb,
  definition: AnyDefinition,
  client: SqlClient,
  inTransaction: boolean,
): AnyDb {
  const runner = runnerOf(db);

  if (!runner) {
    throw new TypeError("better-supabase: the db has no connection");
  }

  const connection: Connection = {
    runner,
    client,
    inTransaction,
    register: (table) => {
      definition.registerTable(table);
    },
    throwAs: definition.options.throwAs,
  };

  const boundTo = (name: string): ((...args: unknown[]) => AnyDb) => {
    // SAFETY: $with, $withoutPlugins and $wrapExecutor are methods that return a db.
    const method = db[name] as (...args: unknown[]) => AnyDb;

    return (...args) =>
      withPostgres(method(...args), definition, client, inTransaction);
  };

  return Object.assign(db, {
    $sql: new SqlBuilderRuntime(connection),
    $transaction: (fn: (tx: AnyDb) => PromiseLike<unknown>) =>
      runTransaction(connection, (scoped) => {
        const tx = rewrapDb(db, () => postgresExecutor(scoped));

        if (!tx) {
          throw new TypeError("better-supabase: the db has no connection");
        }

        return fn(withPostgres(tx, definition, scoped, true));
      }),
    $with: boundTo("$with"),
    $withoutPlugins: boundTo("$withoutPlugins"),
    $wrapExecutor: boundTo("$wrapExecutor"),
  });
}

const NO_SQL =
  "needs direct Postgres: this database runs over PostgREST, which has no SQL and no transactions. Pass createPostgres() to createDatabase()";

/** For callers without types: what PostgREST lacks says so. */
function withoutPostgres(db: AnyDb): AnyDb {
  return Object.defineProperties(db, {
    $sql: {
      configurable: true,
      get(): never {
        throw new DbException(dbError("unsupported", `db.$sql ${NO_SQL}`));
      },
    },
    $transaction: {
      configurable: true,
      value: (): AsyncResult<never> =>
        Results.err(dbError("unsupported", `db.$transaction() ${NO_SQL}`)),
    },
  });
}

function postgresBinder(
  definition: AnyDefinition,
  { postgres }: PostgresTransport,
) {
  return (
    binding: RoleBinding,
    context: RequestContext,
    options: PostgresBindOptions,
  ): AnyDb => {
    const { session } = options;
    let client: SqlClient;

    if (binding.role === "service_role") {
      client = session
        ? {
            queryRaw: (text, params) =>
              postgres.transaction(
                (scoped) => scoped.queryRaw(text, params),
                session,
              ),
            transaction: (fn) => postgres.transaction(fn, session),
          }
        : postgres.admin;
    } else {
      client = postgres.asUser(binding.claims ?? { role: "anon" }, session);
    }

    const executor: Executor = postgresExecutor(client);

    const db: object = definition.connect(
      executor,
      context,
      connectOptions(options, binding.role === "service_role"),
    );

    // SAFETY: a db is an object of repositories and $ methods.
    return withPostgres(db as AnyDb, definition, client, false);
  };
}

function restBinder(
  definition: AnyDefinition,
  { client }: RestTransport<PostgrestClientLike>,
) {
  return (
    binding: RoleBinding,
    context: RequestContext,
    options: RestBindOptions,
  ): AnyDb => {
    const db: object = definition.connect(
      client(binding),
      context,
      connectOptions(options, binding.role === "service_role"),
    );

    // SAFETY: a db is an object of repositories and $ methods.
    return withoutPostgres(db as AnyDb);
  };
}

/**
 * One database for an app, with no query surface until a role is bound:
 *
 * ```ts
 * const database = createDatabase(betterSupabase, {
 *   postgres: createPostgres(),
 * });
 *
 * const db = database.as(claims);
 * await db.customers.list({ limit: 20 });
 * await db.$sql
 *   .from("customers")
 *   .select((t) => ({ id: t.customers.id }))
 *   .all();
 * await db.$transaction((tx) =>
 *   tx.notes.create({ body: "Hi", customerId }),
 * );
 * ```
 *
 * Over direct Postgres all of it is there. Over PostgREST (`{ client }`) the db
 * has the repositories; `$sql` and `$transaction` don't exist in its type and
 * fail with `unsupported` when called anyway.
 */
export function createDatabase<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C,
  P,
  B,
>(
  definition: BetterSupabase<M, D, F, E, C, P, B>,
  transport: PostgresTransport,
): PostgresDatabase<M, F, E, B>;
export function createDatabase<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C,
  P,
  B,
  Client extends PostgrestClientLike,
>(
  definition: BetterSupabase<M, D, F, E, C, P, B>,
  transport: RestTransport<Client>,
): RestDatabase<M, F, E, Client, B>;
export function createDatabase(
  // oxlint-disable-next-line typescript/no-explicit-any -- the overloads carry the schema's types; the class is invariant in them.
  definition: BetterSupabase<any, any, any, any, any, any, any>,
  transport: Transport,
): BetterDatabase<AnyDb> {
  const bind = transport.postgres
    ? postgresBinder(definition, transport)
    : restBinder(definition, transport);

  const database: BetterDatabase<AnyDb> = {
    as(given, options = {}) {
      const role = roleOf(given);

      // A copy, so changing the object later can't change who the db runs as.
      // SAFETY: cloneValue keeps the shape of a plain object.
      const copy = cloneValue(given) as SqlClaims;
      const claims: SqlClaims = { ...copy, role };

      if (role === "anon") {
        return bind(
          { role, claims },
          contextOf({ ...ANON, claims }, options),
          options,
        );
      }

      const { sub, email } = claims;

      return bind(
        { role, claims },
        contextOf(
          sub
            ? userContext(
                {
                  id: sub,
                  role,
                  ...(typeof email === "string" ? { email } : {}),
                },
                claims,
              )
            : { claims },
          options,
        ),
        options,
      );
    },
    asAnon: (options = {}) =>
      bind({ role: "anon" }, contextOf(ANON, options), options),
    asService: (options = {}) =>
      bind({ role: "service_role" }, contextOf(SERVICE, options), options),
  };

  return new Proxy(Object.freeze(database), {
    get(target, name): unknown {
      if (
        typeof name === "string" &&
        !(name in target) &&
        (name.startsWith("$") ||
          name in definition.meta.tables ||
          name in (definition.meta.tableGetters ?? {}))
      ) {
        throw new TypeError(
          `database.${name} does not exist: bind a role first, with database.as(claims), database.asAnon() or database.asService()`,
        );
      }

      const own: object = target;

      // SAFETY: any other name may be absent, so what it holds is unknown.
      return (own as Readonly<Record<PropertyKey, unknown>>)[name];
    },
  });
}
