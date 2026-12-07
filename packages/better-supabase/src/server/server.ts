import type { JWTClaims, UserClaims } from "@supabase/server";
import type { SupabaseClient } from "@supabase/supabase-js";

import { pipeline, seedContext } from "@supabase/middleware";

import type { AuthResolution, AuthState } from "../auth/resolve.ts";
import type { SessionSnapshot } from "../auth/snapshot.ts";
import type { AuthzVersionCache, RequestMemo } from "../core/authorizer.ts";
import type { BetterSupabase } from "../core/define.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { PostgrestClientLike } from "../core/postgrest-executor.ts";
import type { Db } from "../core/repository-types.ts";
import type { SqlClient } from "../postgres/executor.ts";
import type { SessionOptions, SqlClaims } from "../postgres/pool.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { StorageApi } from "../storage/storage-api.ts";
import type { CallState, ServerCore } from "./entries/core.ts";
import type { ReplicaState } from "./replicas.ts";
import type { RequestIds } from "./request-ids.ts";
import type {
  AdminDb,
  BetterServer,
  ContextOptions,
  ServerContext,
  ServerKeys,
  ServerOptions,
} from "./server-types.ts";
import type { ActiveSupport } from "./support.ts";
import type { AccountTransport } from "./suspend-account.ts";

import { authContext } from "../auth/context.ts";
import { contextClaims, narrowCap } from "../auth/delegation.ts";
import { actClaim, userContext } from "../auth/impersonation.ts";
import { getJwks } from "../auth/resolve.ts";
import { sessionCookieName } from "../auth/session.ts";
import { sessionCacheKey, snapshotOf } from "../auth/snapshot.ts";
import { bindAuthorizer, requestMemo } from "../core/authorizer.ts";
import { hooksApiProblem } from "../core/contracts/authorization-hooks.ts";
import { provideConnectionRuntime } from "../core/define-runtime-full.ts";
import { dbError } from "../core/errors.ts";
import { postgrestExecutor } from "../core/postgrest-executor.ts";
import { AsyncResult, err, ok } from "../core/result.ts";
import {
  StatsRecorder,
  ambientFetch,
  ambientStats,
  markAmbientClient,
  recordingFetch,
} from "../core/stats.ts";
import { credentialProviderOf } from "../credentials/provider.ts";
import { ACCOUNT_PARTS, accountClient } from "./account-parts.ts";
import { serverAudit } from "./audit.ts";
import { createClients } from "./clients.ts";
import { currentUserSchema, serverCurrentUser } from "./current-user.ts";
import { delegationCap, ticketSubject } from "./delegation.ts";
import { withServerContext } from "./entries/context.ts";
import { CALL, callOf, registerCore, shareCore } from "./entries/core.ts";
import { withSession } from "./entries/session.ts";
import { withSupport } from "./entries/support.ts";
import { withTenant } from "./entries/tenant.ts";
import { refusingExecutor } from "./refusing-executor.ts";
import {
  DEFAULT_PIN_MS,
  pinnedUntil,
  primaryCookieWrite,
  replicaState,
  routedExecutor,
  withPrimaryPin,
} from "./replicas.ts";
import { requestIdPolicy, sessionWith } from "./request-ids.ts";
import { TENANT_HEADER } from "./server-types.ts";
import { sessionsRuntime } from "./sessions-runtime.ts";
import { serverSessions } from "./sessions.ts";
import { supportOff } from "./support-off.ts";
import { supportStorage } from "./support-storage.ts";
import { serverTransaction } from "./transaction.ts";
import { warmAuthorization, warmUp } from "./warm.ts";

provideConnectionRuntime();

/** The header `better_supabase.acting_member()` reads for a service caller. */
const ACTOR_HEADER = "x-bsb-actor";

const APPROVAL_PATTERN = /^[A-Za-z0-9._:;,@/+=-]{1,256}$/;

/** A scope's request ids plus the approval id the client resumes with. */
interface ScopeIds extends RequestIds {
  readonly approval?: string;
}

/**
 * A framework adapter's server: `server` plus the adapter's own methods,
 * without reading the lazy `env` getter. `extra` can't replace a `BetterServer`
 * method.
 */
export function extendServer<R extends object>(
  server: object,
  extra: Omit<R, ServerKeys>,
): R {
  const extended = Object.defineProperties(
    {},
    {
      ...Object.getOwnPropertyDescriptors(server),
      ...Object.getOwnPropertyDescriptors(extra),
    },
  );

  shareCore(server, extended);

  // SAFETY: the descriptors copy every property of server and extra, getters included.
  return extended as R;
}

/**
 * Server-side entry point for APIs, jobs, MCP servers and framework adapters.
 * Holds the secrets; `betterSupabase` stays isomorphic.
 */
export function createServer<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
  V extends AuthzVersionCache = AuthzVersionCache,
>(
  betterSupabase: BetterSupabase<M, D, F, E, C, P, B>,
  options: ServerOptions<V> = {},
): BetterServer<M, F, E, C, P, B, V> {
  const credentials =
    options.credentials === undefined
      ? {}
      : { credentials: credentialProviderOf(options.credentials) };

  const { env, lite, verifiedTokens, resolve } = sessionsRuntime(
    betterSupabase,
    options,
  );

  const {
    executorOptions,
    tunedExecutor,
    serviceClient,
    readUrl,
    apiKeyClient,
    bearerClients,
    contextClient,
    restAt,
  } = createClients({
    options,
    env,
    definitionExecutor: betterSupabase.executorOptions(),
    lite,
  });

  const schema = currentUserSchema({}, options, betterSupabase);

  const accountTransport = (): AccountTransport =>
    accountClient(options.postgres?.admin, serviceClient, schema);

  const tuned = (rest: PostgrestClientLike) =>
    tunedExecutor ? { executor: postgrestExecutor(rest, executorOptions) } : {};

  /** `$client` stays the full Supabase client, built when first read. */
  const withLazyClient = <T extends object>(
    db: T,
    client: () => SupabaseClient,
  ): T =>
    Object.defineProperty(db, "$client", {
      get: client,
      enumerable: true,
      configurable: true,
    });

  const dbFor = (
    auth: AuthState,
    context: RequestContext = {},
  ): Db<M, F, E, SupabaseClient, B> => {
    let supabase: SupabaseClient | undefined;
    const rest = restAt(env().url, auth);

    // `db.$storage` and `db.$buckets` build the full client on first use.
    const storage: StorageApi = {
      from: (bucket) => (supabase ??= contextClient(auth)).storage.from(bucket),
    };

    // SAFETY: `$client` is redefined below to return the SupabaseClient.
    const db = betterSupabase.connect(
      rest,
      { ...authContext(auth), ...context },
      auth.kind === "invalid"
        ? { executor: refusingExecutor(auth.error), storage }
        : { ...tuned(rest), storage },
    ) as Db<M, F, E, SupabaseClient, B>;

    return withLazyClient(db, () => (supabase ??= contextClient(auth)));
  };

  const sqlFor = (
    claims: SqlClaims,
    context: RequestContext,
    stats?: StatsRecorder,
    session?: SessionOptions,
    storage?: StorageApi,
  ): Db<M, F, E, undefined, B> => {
    if (!options.postgres) {
      throw new TypeError(
        "Direct Postgres access needs createServer(betterSupabase, { postgres: createPostgres() }); an API key can run over PostgREST with ServerOptions.apiKeyToken instead",
      );
    }

    return betterSupabase.connect(
      session
        ? options.postgres.executorFor(claims, session)
        : options.postgres.executorFor(claims),
      context,
      { ...(stats ? { stats } : {}), ...(storage ? { storage } : {}) },
    );
  };

  /** `ServerOptions.tenant` outside `context()`, where it can't be awaited. */
  const syncTenant = (
    request: Request,
    auth: AuthState,
  ): string | undefined => {
    const tenant = options.tenant?.(request, auth);

    if (tenant !== undefined && typeof tenant !== "string") {
      throw new TypeError(
        "ServerOptions.tenant returned a promise: use context(request), or pass { tenant } to contextFromResolution",
      );
    }

    return tenant;
  };

  const pinMs = options.replicas?.pinMs ?? DEFAULT_PIN_MS;
  const idPolicy = requestIdPolicy(options.requestIds);
  const approvalHeader = options.approval?.header?.toLowerCase();

  /**
   * The request ids, and the approval id from `contextOptions.approval` or the
   * configured header. Without `ServerOptions.approval.header` no header is
   * read.
   */
  const scopeIds = (
    request: Request | undefined,
    contextOptions: ContextOptions,
  ): ScopeIds => {
    const approval =
      contextOptions.approval ??
      (approvalHeader && request
        ? (request.headers.get(approvalHeader) ?? undefined)
        : undefined);

    return {
      ...idPolicy.forRequest(request, contextOptions),
      ...(approval !== undefined && APPROVAL_PATTERN.test(approval)
        ? { approval }
        : {}),
    };
  };

  if (options.support && !options.postgres) {
    throw new TypeError(
      "Support sessions need createServer(betterSupabase, { postgres: createPostgres(), support })",
    );
  }

  const hooksProblem =
    options.authorization === undefined
      ? undefined
      : hooksApiProblem(options.authorization);

  if (hooksProblem !== undefined) {
    throw new TypeError(hooksProblem);
  }

  const audit = serverAudit(betterSupabase, options.audit);

  const support = options.support
    ? options.support.create(
        betterSupabase.events,
        options.auth?.claims ?? betterSupabase.claimsSchema,
        betterSupabase.temporal,
        options.authorization,
      )
    : supportOff;

  /**
   * The authorization scope of one context: its memo, its session cache key
   * when there is a verified user session, and the request id every check in
   * the scope shares.
   */
  const authzScope = (
    ids: ScopeIds,
    auth?: AuthState<C, P>,
  ): {
    readonly memo: RequestMemo;
    readonly requestId?: string;
    readonly approval?: string;
    readonly sessionKey?: string;
  } => {
    const snapshot = auth ? snapshotOf(auth) : null;

    return {
      memo: requestMemo(),
      ...(ids.requestId === undefined ? {} : { requestId: ids.requestId }),
      ...(ids.approval === undefined ? {} : { approval: ids.approval }),
      ...(snapshot ? { sessionKey: sessionCacheKey(snapshot) } : {}),
    };
  };

  /**
   * The target's context in a support session. Queries run over direct Postgres
   * with the target's claims plus `act`, read-only unless the session allows
   * writes; nothing reaches Supabase with the admin's token.
   */
  const supportContextFor = (
    resolution: AuthResolution<C, P>,
    active: ActiveSupport,
    parent: StatsRecorder | undefined,
    tenant: string | undefined,
    ids: ScopeIds,
  ): ServerContext<M, F, E, C, P, B> => {
    const { session, claims } = active;

    const record = (key: string): Record<string, unknown> | undefined => {
      const value = claims[key];

      return typeof value === "object" &&
        value !== null &&
        !Array.isArray(value)
        ? Object.fromEntries(Object.entries(value))
        : undefined;
    };

    const appMetadata = record("app_metadata");
    const userMetadata = record("user_metadata");

    const user: UserClaims = {
      id: session.targetUserId,
      role:
        typeof claims["role"] === "string" ? claims["role"] : "authenticated",
      ...(typeof claims["email"] === "string"
        ? { email: claims["email"] }
        : {}),
      ...(appMetadata ? { appMetadata } : {}),
      ...(userMetadata ? { userMetadata } : {}),
    };

    const auth: AuthState<C, P> = {
      kind: "user",
      token: "",
      // SAFETY: support.current() ran the claims schema over these claims.
      claims: claims as JWTClaims & C,
      user,
      source: "support",
      expiresAt: Math.floor(session.expiresAt.epochMilliseconds / 1000),
    };

    const scope = tenant ?? session.tenant;
    const base = userContext(user, claims);
    const authz = authzScope(ids);

    const context: RequestContext = {
      ...base,
      ...(scope === undefined ? {} : { tenant: scope }),
      ...authz,
    };

    const sessionOptions = sessionWith(ids, scope, session.readOnly);
    const recorder = new StatsRecorder(parent);
    // SAFETY: SqlClaims is the JWT payload; claims holds the target's.
    const sqlClaims = claims as SqlClaims;

    const unavailable = (): never => {
      throw new TypeError(
        "ctx.supabase and ctx.db.$client are not available in a support session; ctx.db and ctx.sql run as the target",
      );
    };

    let db: Db<M, F, E, SupabaseClient, B> | undefined;
    let sql: Db<M, F, E, undefined, B> | undefined;
    let storage: StorageApi | undefined;

    const targetStorage = (): StorageApi => {
      const postgres = options.postgres;

      if (!postgres) {
        throw new TypeError(
          "Support sessions need createServer(betterSupabase, { postgres: createPostgres(), support })",
        );
      }

      let asTarget: SqlClient | undefined;

      const target = (): SqlClient =>
        (asTarget ??= postgres.asUser(sqlClaims, sessionOptions));

      storage ??= supportStorage({
        admin: { from: (bucket) => serviceClient().storage.from(bucket) },
        sql: {
          queryRaw: <T>(text: string, params?: unknown[]) =>
            target().queryRaw<T>(text, params),
          transaction: <T>(fn: (client: SqlClient) => Promise<T>) =>
            target().transaction?.(fn) ??
            Promise.reject(
              new TypeError("The target's SQL client has no transaction"),
            ),
        },
        adminSql: postgres.admin,
        session,
        readOnly: session.readOnly,
      });

      return storage;
    };

    return {
      ...credentials,
      ...ids,
      memo: authz.memo,
      auth,
      resolution,
      support: active,
      get storage() {
        return targetStorage();
      },
      get supabase(): SupabaseClient {
        return unavailable();
      },
      get db() {
        // SAFETY: `$client` is redefined to throw, so no caller gets a client.
        // oxlint-disable-next-line anti-slop/no-chained-type-assertions -- the repositories are the same; only `$client`'s type differs, and it throws.
        db ??= Object.defineProperty(
          sqlFor(sqlClaims, context, recorder, sessionOptions, targetStorage()),
          "$client",
          { get: unavailable, enumerable: true, configurable: true },
        ) as unknown as Db<M, F, E, SupabaseClient, B>;

        return db;
      },
      get sql() {
        sql ??= sqlFor(
          sqlClaims,
          context,
          recorder,
          sessionOptions,
          targetStorage(),
        );

        return sql;
      },
      replica: undefined,
      stats: () => recorder.snapshot(),
      apply: (response) => resolution.apply(response),
      cookies: () => resolution.cookies,
    };
  };

  /**
   * An API key's context. There is no JWT for PostgREST, so `ctx.db` and
   * `ctx.sql` run over direct Postgres with the key's synthesized claims,
   * scoped to its organization unless the tenant option names another. Without
   * `postgres`, `ServerOptions.apiKeyToken` mints a token for the same claims
   * and `ctx.db` and `ctx.supabase` run over PostgREST with it.
   */
  const apiKeyContextFor = (
    resolution: AuthResolution<C, P>,
    auth: Extract<AuthState, { kind: "apiKey" }>,
    requestHeaders: Readonly<Record<string, string>>,
    parent: StatsRecorder | undefined,
    tenant: string | undefined,
    ids: ScopeIds,
  ): ServerContext<M, F, E, C, P, B> => {
    const scope = tenant ?? auth.organizationId;
    const base = authContext(auth);
    const authz = authzScope(ids, auth);

    const context: RequestContext = {
      ...base,
      ...(scope === undefined ? {} : { tenant: scope }),
      ...authz,
    };

    const session = sessionWith(ids, scope);
    const recorder = new StatsRecorder(parent);
    let db: Db<M, F, E, SupabaseClient, B> | undefined;
    let sql: Db<M, F, E, undefined, B> | undefined;
    const mint = options.postgres ? undefined : options.apiKeyToken;
    let token: Promise<string> | undefined;

    // shortcut: one token per context, so a context must not outlive the
    // signer's lifetime; mint per request when that changes.
    const minted =
      mint === undefined
        ? undefined
        : bearerClients(() => (token ??= Promise.resolve(mint(auth))), {
            ...idPolicy.headers(ids),
            ...requestHeaders,
            ...(scope === undefined ? {} : { [TENANT_HEADER]: scope }),
          });

    return {
      ...credentials,
      ...ids,
      memo: authz.memo,
      auth: resolution.auth,
      resolution,
      get supabase(): SupabaseClient {
        return minted ? minted.client() : apiKeyClient();
      },
      get db() {
        if (minted) {
          // SAFETY: `$client` is redefined to return the SupabaseClient.
          db ??= withLazyClient(
            betterSupabase.connect(minted.rest, context, {
              stats: recorder,
              storage: {
                from: (bucket) => minted.client().storage.from(bucket),
              },
              ...tuned(minted.rest),
            }) as Db<M, F, E, SupabaseClient, B>,
            minted.client,
          );

          return db;
        }

        // SAFETY: `$client` is redefined to throw, so no caller gets a client.
        // oxlint-disable-next-line anti-slop/no-chained-type-assertions -- the repositories are the same; only `$client`'s type differs, and it throws.
        db ??= Object.defineProperty(
          sqlFor(auth.claims, context, recorder, session),
          "$client",
          { get: apiKeyClient, enumerable: true, configurable: true },
        ) as unknown as Db<M, F, E, SupabaseClient, B>;

        return db;
      },
      get sql() {
        if (!options.postgres) {
          return;
        }

        sql ??= sqlFor(auth.claims, context, recorder, session);

        return sql;
      },
      replica: undefined,
      stats: () => recorder.snapshot(),
      apply: (response) => resolution.apply(response),
      cookies: () => resolution.cookies,
    };
  };

  /**
   * Clients and repositories are built on first access: most scopes use one of
   * them.
   */
  const contextFor = (
    resolution: AuthResolution<C, P>,
    requestHeaders: Readonly<Record<string, string>>,
    parent: StatsRecorder | undefined,
    until = 0,
    tenant?: string,
    active?: ActiveSupport,
    ids: ScopeIds = {},
  ): ServerContext<M, F, E, C, P, B> => {
    if (active) {
      return supportContextFor(resolution, active, parent, tenant, ids);
    }

    const { auth } = resolution;

    if (auth.kind === "apiKey") {
      return apiKeyContextFor(
        resolution,
        auth,
        requestHeaders,
        parent,
        tenant,
        ids,
      );
    }

    const authz = authzScope(ids, auth);

    const context: RequestContext = {
      ...authContext(auth),
      ...(tenant === undefined ? {} : { tenant }),
      ...authz,
    };

    const clientHeaders =
      tenant === undefined
        ? requestHeaders
        : { ...requestHeaders, [TENANT_HEADER]: tenant };

    const headers = { ...idPolicy.headers(ids), ...clientHeaders };
    const sharesClient = auth.kind !== "user";
    const session = sessionWith(ids, tenant);
    const recorder = new StatsRecorder(parent);
    let supabase: SupabaseClient | undefined;
    let db: Db<M, F, E, SupabaseClient, B> | undefined;
    let sql: Db<M, F, E, undefined, B> | undefined;

    const sqlClaims: SqlClaims | undefined =
      auth.kind === "user"
        ? auth.claims
        : auth.kind === "none"
          ? { role: "anon" }
          : undefined;

    // With a request recorder, the raw client records its own calls, so `db`
    // keeps its own PostgREST client and its calls aren't counted twice.
    // Without one, a client built while the debug collector runs counts its
    // calls on whichever request it is used in.
    const ambient = !parent && ambientStats() !== undefined;

    const recording = parent
      ? recordingFetch(recorder, () => options.fetch ?? globalThis.fetch)
      : ambient
        ? ambientFetch(() => options.fetch ?? globalThis.fetch)
        : undefined;

    const client = (): SupabaseClient => {
      if (supabase) {
        return supabase;
      }

      supabase = contextClient(
        auth,
        sharesClient ? clientHeaders : headers,
        recording,
      );

      return ambient ? markAmbientClient(supabase) : supabase;
    };

    let replica: ReplicaState | undefined;

    const replicaUrl = (): string | undefined => {
      const url = readUrl();

      if (url) {
        replica ??= replicaState(until);
      }

      return url;
    };

    return {
      ...credentials,
      ...ids,
      memo: authz.memo,
      ...(authz.sessionKey === undefined
        ? {}
        : { sessionKey: authz.sessionKey }),
      auth,
      resolution,
      get supabase() {
        return client();
      },
      get db() {
        if (db) {
          return db;
        }

        const url = replicaUrl();

        const rest: PostgrestClientLike =
          (sharesClient || recording ? undefined : supabase) ??
          restAt(env().url, auth, headers);

        const connected = betterSupabase.connect(rest, context, {
          stats: recorder,
          storage: { from: (bucket) => client().storage.from(bucket) },
          ...(auth.kind === "invalid"
            ? { executor: refusingExecutor(auth.error) }
            : url && replica
              ? {
                  executor: routedExecutor(
                    postgrestExecutor(rest, executorOptions),
                    postgrestExecutor(
                      restAt(url, auth, headers),
                      executorOptions,
                    ),
                    replica,
                  ),
                }
              : tuned(rest)),
        });

        // SAFETY: `$client` is redefined to return the SupabaseClient.
        db = withLazyClient(
          connected as Db<M, F, E, SupabaseClient, B>,
          client,
        );

        return db;
      },
      get replica() {
        replicaUrl();

        return replica;
      },
      get sql() {
        if (!options.postgres || !sqlClaims) {
          return;
        }

        sql ??= sqlFor(sqlClaims, context, recorder, session);

        return sql;
      },
      stats: () => recorder.snapshot(),
      apply: (response) =>
        withPrimaryPin(resolution.apply(response), replica, pinMs),
      cookies: () => {
        const pin = primaryCookieWrite(replica, pinMs);

        return pin ? [...resolution.cookies, pin] : resolution.cookies;
      },
    };
  };

  const fromResolution = (
    resolution: AuthResolution<C, P>,
    request: Request,
    contextOptions: ContextOptions,
    tenant: string | undefined,
  ): ServerContext<M, F, E, C, P, B> =>
    contextFor(
      resolution,
      options.headers?.(request) ?? {},
      contextOptions.stats,
      contextOptions.pinnedUntil ??
        (readUrl() ? pinnedUntil(resolution.requestCookies) : 0),
      tenant,
      contextOptions.support,
      scopeIds(request, contextOptions),
    );

  /**
   * One context per request and `refresh`/`cookies` pair: Server Components ask
   * repeatedly.
   */
  /**
   * Without `tenant` and `support` there is nothing for the entries to compose,
   * so `context()` resolves and builds the context directly; the fold stays for
   * servers that configure either.
   */
  const straight =
    options.tenant === undefined && options.support === undefined;

  const contextMemo = new WeakMap<
    Request,
    Map<string, Promise<ServerContext<M, F, E, C, P, B>>>
  >();

  // The authorizer and the hooks warm once per process, however often warm() runs.
  let authorizationWarm: Promise<void> | undefined;

  const authorizer = bindAuthorizer(
    options.authorizer,
    options.versions ? { versions: options.versions } : {},
  );

  const { snapshot, contextFromSession, sessions, evictSession } =
    serverSessions<C, P, ServerContext<M, F, E, C, P, B>, ContextOptions>({
      resolve,
      memo: verifiedTokens,
      versions: options.versions,
      contextFor: (auth, contextOptions: ContextOptions) =>
        contextFor(
          {
            auth,
            cookies: [],
            headers: {},
            requestCookies: [],
            apply: (response) => response,
          },
          {},
          contextOptions.stats,
          contextOptions.pinnedUntil,
          contextOptions.tenant,
          contextOptions.support,
          scopeIds(undefined, contextOptions),
        ),
    });

  const boot = serverCurrentUser<
    ServerContext<M, F, E, C, P, B>,
    C,
    P,
    SessionSnapshot<C>
  >(betterSupabase, options, () => server);

  const server: BetterServer<M, F, E, C, P, B, V> = {
    currentUserFor: boot.currentUserFor,
    accessFor: boot.accessFor,
    get env() {
      return env();
    },
    events: betterSupabase.events,
    authorizer,
    authorization: options.authorization,
    versions: options.versions,
    snapshot,
    contextFromSession,
    sessions,
    evictSession,
    resolve,
    contextClient,
    warm: (warmOptions) =>
      warmUp(
        {
          authorization: () => {
            authorizationWarm ??= warmAuthorization([
              options.authorizer,
              options.authorization,
            ]);

            return authorizationWarm;
          },
          url: () => env().url,
          readUrl,
          publishableKey: () => env().publishableKey,
          fetch: options.fetch ?? globalThis.fetch,
          jwks: () =>
            lite || options.auth?.jwks !== undefined
              ? undefined
              : getJwks({ ...options.auth, env: env() }),
        },
        warmOptions,
      ),
    dbFor: (auth, context, dbOptions) =>
      dbOptions?.support
        ? supportContextFor(
            {
              // SAFETY: a support context only reads `auth` back for ctx.auth.
              auth: auth as AuthState<C, P>,
              cookies: [],
              headers: {},
              requestCookies: [],
              apply: (response) => response,
            },
            dbOptions.support,
            undefined,
            context?.tenant,
            {},
          ).db
        : dbFor(auth, context),
    contextFor: (auth, contextOptions = {}) =>
      contextFor(
        {
          auth,
          cookies: [],
          headers: {},
          requestCookies: [],
          apply: (response) => response,
        },
        {},
        contextOptions.stats,
        contextOptions.pinnedUntil,
        contextOptions.tenant,
        contextOptions.support,
        scopeIds(undefined, contextOptions),
      ),
    context(request, contextOptions = {}) {
      const { refresh, cookies, ...rest } = contextOptions;

      const key =
        Object.keys(rest).length === 0
          ? `${String(refresh ?? false)}:${String(cookies ?? true)}`
          : undefined;

      let byOptions = key ? contextMemo.get(request) : undefined;
      const known = key ? byOptions?.get(key) : undefined;

      if (known) {
        return known;
      }

      const resolving = straight
        ? (async () =>
            fromResolution(
              await resolve(request, {
                refresh: refresh ?? false,
                ...(cookies === undefined ? {} : { cookies }),
              }),
              request,
              contextOptions,
              contextOptions.tenant,
            ))()
        : (async () => {
            const call: CallState = { options: contextOptions };
            await fold(request, { ...seedContext(), [CALL]: call });

            // SAFETY: the fold's terminal stored this call's ServerContext.
            return call.context as ServerContext<M, F, E, C, P, B>;
          })();

      if (key) {
        if (!byOptions) {
          byOptions = new Map();
          contextMemo.set(request, byOptions);
        }

        const memo = byOptions;
        memo.set(key, resolving);
        resolving.catch(() => {
          if (memo.get(key) === resolving) {
            memo.delete(key);
          }
        });
      }

      return resolving;
    },
    contextFromResolution: (resolution, request, contextOptions = {}) =>
      fromResolution(
        resolution,
        request,
        contextOptions,
        contextOptions.tenant ?? syncTenant(request, resolution.auth),
      ),
    admin: (context = {}, adminOptions = {}) => {
      // `as` names the member the write is for: the `x-bsb-actor` header makes
      // `acting_member()` return it, for audit entries and `set_actor()`.
      const client =
        adminOptions.as === undefined && adminOptions.headers === undefined
          ? serviceClient()
          : contextClient(
              { kind: "secret", keyName: "secret" },
              {
                ...adminOptions.headers,
                ...(adminOptions.as === undefined
                  ? {}
                  : { [ACTOR_HEADER]: adminOptions.as }),
              },
            );

      const db = betterSupabase.connect(
        client,
        {
          actor: { id: "service", kind: "service", role: "service_role" },
          claims: { role: "service_role" },
          ...context,
        },
        {
          admin: true,
          ...(adminOptions.stats && { stats: adminOptions.stats }),
          ...tuned(client),
        },
      );

      // SAFETY: `$authAdmin` is the one property AdminDb adds to Db.
      return Object.defineProperty(db, "$authAdmin", {
        get: () => client.auth.admin,
      }) as AdminDb<M, F, E, B>;
    },
    support,
    [ACCOUNT_PARTS]: {
      betterSupabase,
      service: serviceClient,
      sql: options.postgres?.admin,
      transport: accountTransport,
      audit,
    },
    actingAs: (userId, claims = {}, impersonation) => {
      const full: SqlClaims = {
        role: "authenticated",
        ...claims,
        sub: userId,
        ...(impersonation ? { act: actClaim(impersonation) } : {}),
      };

      return sqlFor(full, {
        actor: {
          id: userId,
          kind: "user",
          role: full.role ?? "authenticated",
          ...(impersonation ? { impersonator: impersonation.actor } : {}),
        },
        claims: full,
      });
    },
    transaction: serverTransaction(options.postgres, betterSupabase),
    forContext: (context, forOptions = {}) =>
      AsyncResult.from(async () => {
        const subject = await ticketSubject(
          context,
          forOptions.ticket ?? options.authorization?.tickets?.subject,
        );

        if (!subject.ok) {
          return subject;
        }

        const target = subject.data;
        const { tenant } = target;
        const checked = contextClaims(target);

        if (!checked.ok) {
          return err(dbError("forbidden", checked.message));
        }

        if (!options.postgres) {
          return err(
            dbError(
              "invalid_request",
              "Direct Postgres access needs createServer(betterSupabase, { postgres: createPostgres() })",
            ),
          );
        }

        const userId = checked.claims.sub;
        const extra = (await options.claimsFor?.(userId, target)) ?? {};

        const permissions = narrowCap(
          await delegationCap(
            target,
            userId,
            options.authorization?.delegation?.permissions,
          ),
          forOptions.permissions,
        );

        const built = contextClaims(target, {
          extra,
          ...(forOptions.reason === undefined
            ? {}
            : { reason: forOptions.reason }),
          ...(permissions === undefined ? {} : { permissions }),
        });

        if (!built.ok) {
          return err(dbError("forbidden", built.message));
        }

        const { claims, impersonator, readOnly } = built;
        const session = sessionWith({}, tenant, readOnly);

        return ok(
          sqlFor(
            claims,
            {
              actor: {
                id: userId,
                kind: "user",
                role: "authenticated",
                ...(impersonator ? { impersonator } : {}),
              },
              claims,
              ...(tenant === undefined ? {} : { tenant }),
            },
            undefined,
            session,
          ),
        );
      }),
  };

  const core: ServerCore<M, F, E, C, P, B> = {
    events: betterSupabase.events,
    pinMs,
    resolve,
    sessionCookie: () =>
      options.auth?.cookie?.name ?? sessionCookieName(env().url),
    tenant: (request, auth) => options.tenant?.(request, auth),
    support: (request, auth) => support.current(request, auth),
    context: (resolution, request, contextOptions, tenant) =>
      fromResolution(resolution, request, contextOptions, tenant),
  };

  registerCore(server, core);

  const fold = pipeline(
    [
      withSession(core),
      withTenant(core),
      withSupport(core),
      withServerContext(core),
    ] as const,
    (_request, ctx) => {
      const call = callOf(ctx);

      if (call) {
        call.context = ctx.bsb;
      }

      return Promise.resolve(new Response(null, { status: 204 }));
    },
  );

  return server;
}
