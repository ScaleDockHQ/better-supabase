import type { SupabaseClient } from "@supabase/supabase-js";

import type { ImpersonationOptions } from "../auth/impersonation.ts";
import type {
  AuthResolution,
  AuthState,
  ResolveAuthOptions,
  ResolvePhase,
} from "../auth/resolve.ts";
import type { CookieWrite } from "../auth/session.ts";
import type {
  SessionMemoOptions,
  SessionMemoStats,
  SessionSnapshot,
} from "../auth/snapshot.ts";
import type {
  AnyAuthorizer,
  AuthzVersionCache,
  RequestMemo,
} from "../core/authorizer.ts";
import type {
  AuthorizationHooks,
  TicketSubject,
} from "../core/contracts/authorization-hooks.ts";
import type { EventHub } from "../core/events.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { ReadSet, ReadSetResult } from "../core/read-set.ts";
import type { Db } from "../core/repository-types.ts";
import type { AsyncResult } from "../core/result.ts";
import type { StatsRecorder, DbStats } from "../core/stats.ts";
import type { CredentialProvider } from "../credentials/provider.ts";
import type { BetterSupabaseEnv, EnvSource } from "../env/index.ts";
import type { EventSink } from "../events/index.ts";
import type {
  BetterPostgres,
  SessionOptions,
  SqlClaims,
} from "../postgres/pool.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { StorageApi } from "../storage/storage-api.ts";
import type { ACCOUNT_PARTS, AccountParts } from "./account-parts.ts";
import type {
  Access,
  AccessForOptions,
  CurrentUser,
  CurrentUserCallOptions,
} from "./current-user.ts";
import type { LiteDriver } from "./lite.ts";
import type { ReplicaState } from "./replicas.ts";
import type { RequestIdOptions } from "./request-ids.ts";
import type { ActiveSupport, SupportApi, SupportSessions } from "./support.ts";
import type { WarmOptions, WarmReport } from "./warm.ts";

/**
 * PostgREST request settings for the caller's repositories and the shared
 * service and anon clients, the `db` options supabase-js takes.
 */
export interface ServerDbOptions {
  /**
   * Aborts each PostgREST request after this many milliseconds with a `timeout`
   * error.
   */
  readonly timeout?: number;
  /**
   * Postgrest-js retries of idempotent requests (GET and HEAD) on network
   * errors, 503 and 520. Defaults to postgrest-js's setting, which is on.
   */
  readonly retry?: boolean;
  /**
   * The longest query string one read sends. Defaults to the definition's
   * `urlLengthLimit`, else 6000.
   */
  readonly urlLengthLimit?: number;
  /**
   * The most PostgREST requests one request context (`ctx.db`, `admin()`, a
   * job's `db`) has in flight at once; later ones wait for a free slot, in
   * order. It keeps one wide fan-out from taking the whole PostgREST pool from
   * the other requests. Each database has its own pool, so a read replica gets
   * its own limit of this size. Defaults to the definition's `concurrency`,
   * else 8; `Infinity` turns the limit off. The server options page and
   * decision 1312 have the measured trade-off.
   */
  readonly concurrency?: number;
  /**
   * The base wait, in milliseconds, before a read that PostgREST answered with
   * `PGRST003` (no pool connection free in time) is sent once more. Writes are
   * never sent twice, and `retry: false` turns it off. Defaults to 100.
   */
  readonly readRetryDelayMs?: number;
}

export interface ServerOptions<
  V extends AuthzVersionCache = AuthzVersionCache,
> {
  /**
   * A loaded env, or the variables to load it from (`{ SUPABASE_URL, ... }`),
   * read without falling back to the runtime's. Defaults to the variables
   * `getEnv` from `@supabase/middleware` reads: Workers bindings, then
   * `process.env`, then `Deno.env`.
   */
  readonly env?: BetterSupabaseEnv | EnvSource;
  /** Enables `ctx.sql` and `actingAs()`. */
  readonly postgres?: BetterPostgres;
  /**
   * Mints a short-lived JWT for an API key's claims, such as
   * `apiKeyTokenSigner(...)`, so an API key's `ctx.db` and `ctx.supabase` run
   * over PostgREST under RLS when the server has no `postgres`. PostgREST
   * accepts the token only when the project trusts its signing key. With
   * `postgres`, queries keep running there and this is not called.
   */
  readonly apiKeyToken?: (
    auth: Extract<AuthState, { readonly kind: "apiKey" }>,
  ) => string | PromiseLike<string>;
  readonly auth?: Omit<ResolveAuthOptions, "env">;
  /**
   * `"lite"` for Supabase Lite: tokens verify with `SUPABASE_JWT_SECRET`, no
   * JWKS prefetch, and `rpc()` is `unsupported` on its SQLite drivers.
   */
  readonly backend?: "supabase" | "lite";
  /**
   * Lite's `[db] driver`, default `sqlite-postgres`; `postgres` needs
   * `postgres`.
   */
  readonly liteDriver?: LiteDriver;
  /**
   * Fetch the JWKS when the server is created, so the first request verifies
   * its token without waiting for it. Applies when neither `auth.jwks` nor
   * `env.jwks` (`SUPABASE_JWKS`) holds the keys inline. Defaults to true,
   * except under `NODE_ENV=test`.
   */
  readonly prefetchJwks?: boolean;
  /**
   * Extra headers on the caller's PostgREST requests, readable in Postgres as
   * `current_setting('request.headers')` (channel, request id, client IP for
   * audit).
   */
  readonly headers?: (request: Request) => Readonly<Record<string, string>>;
  readonly requestIds?: RequestIdOptions | false;
  /**
   * PostgREST URL for the caller's reads: a read replica or the `<ref>-all`
   * load balancer. Defaults to `SUPABASE_READ_URL`; `false` reads from the
   * primary.
   */
  readonly readUrl?: string | false;
  /**
   * `fetch` for the PostgREST and supabase-js clients, e.g. `tracedFetch()`
   * from `better-supabase/otel`. Auth refreshes use `auth.fetch`.
   */
  readonly fetch?: typeof globalThis.fetch;
  readonly replicas?: {
    /**
     * How long the next requests read from the primary after a write. Defaults
     * to 5 s.
     */
    readonly pinMs?: number;
  };
  /**
   * The active tenant of a request when it doesn't come from a claim, e.g. from
   * a URL slug (`blocks.permissions.activeTenant: 'resolver'`). It becomes
   * `context.tenant` for `membershipsExtension()`, the `better_supabase.tenant`
   * setting over Postgres and the `bsb-tenant` header over PostgREST, which
   * `current_tenant_id()` reads only while the caller is a member. Async
   * resolvers need `context(request)`; `contextFromResolution` takes
   * `options.tenant` instead. Under `createNext`, Server Components and actions
   * pass a request with the incoming headers and a placeholder URL, so read a
   * header there, not the path.
   */
  readonly tenant?: (
    request: Request,
    auth: AuthState,
  ) => string | undefined | PromiseLike<string | undefined>;
  /**
   * Support sessions ("view as user") from `supportSessions(options)`: a
   * platform admin's requests that carry the support cookie run as the target
   * user, read-only by default. Needs `postgres`, since the target's queries
   * run over direct Postgres.
   */
  readonly support?: SupportSessions;
  /**
   * The claims `forContext()` adds for a user, the ones a custom access token
   * hook would put in their token (roles, organization lists). Read them fresh:
   * a job can run after the user lost access. `sub`, `role`, `act` and
   * `tenant_id` come from the context and win.
   */
  readonly claimsFor?: (
    userId: string,
    context: RequestContext,
  ) => SqlClaims | PromiseLike<SqlClaims>;
  /**
   * PostgREST request settings: `timeout`, `retry`, `urlLengthLimit`,
   * `concurrency` and `readRetryDelayMs`.
   */
  readonly db?: ServerDbOptions;
  /**
   * Resolves the `credential_ref`s third-party calls use, e.g.
   * `vaultCredentials()` from `better-supabase/credentials`. It becomes
   * `ctx.credentials`; pass `subjectFor(ctx)` as the subject.
   */
  readonly credentials?: CredentialProvider;
  /**
   * Where the server's audit trail goes, such as `audit.sink()` from
   * `better-supabase/blocks/audit`. `suspendAccount`, `deleteAccount` and
   * `endSessions` send `dev.better-supabase.account.*` CloudEvents, and
   * `support_session.denied` events are forwarded. A failed send is logged and
   * never fails the action.
   */
  readonly audit?: EventSink;
  /**
   * The authorization decision point (`Authorizer` v1) that resources, actions,
   * routes and MCP tools ask for their `permission`. Without one, a declared
   * permission denies.
   */
  readonly authorizer?: AnyAuthorizer<V>;
  /**
   * The runtime hooks of an authorization provider (`AuthorizationHooks` v1).
   * Support sessions read `support.authorize` and `approverOf`, and
   * `forContext` reads `tickets.subject`, when their own options are unset.
   */
  readonly authorization?: AuthorizationHooks;
  /**
   * The authorization library's version cache, created once at module scope. It
   * reaches every authorizer decision (`AuthorizerRuntime.versions`), and
   * `evictSession` evicts the user from it.
   */
  readonly versions?: V;
  /**
   * Where a client sends the approval id it resumes with after an
   * `approval-required` refusal. Without `header` no request header is read.
   * The id reaches `RequestContext.approval` and the authorizer's
   * `context.approval`, never the subject.
   */
  readonly approval?: ApprovalOptions;
  /**
   * The server's one verified-token memo, shared by the proxy, contexts,
   * `snapshot()` and adapters: size and lifetime, or `false` to verify the
   * token on every call.
   */
  readonly sessions?: SessionMemoOptions | false;
  /**
   * The schema bootstrap calls run in. Defaults to the one `gen` records from
   * the sessions block (`blocks.sessions.api`, then `sql.api`, then its
   * `schema`), else `better_supabase`.
   */
  readonly currentUserSchema?: string;
}

/** How the server reads the approval id a client resumes with. */
export interface ApprovalOptions {
  /** The request header that carries the approval id, e.g. `x-approval-id`. */
  readonly header?: string;
}

/** The verified-session memo of a server (`server.sessions`). */
export interface ServerSessions<C = unknown, P = unknown> {
  stats(): SessionMemoStats;
  /**
   * Stores a user verified elsewhere (the proxy after a refresh, a sign-in), so
   * the render's first scope doesn't verify again.
   */
  seed(auth: AuthState<C, P>): Promise<void>;
  /** Forgets a user's sessions (sign-out, role change). */
  evict(userId: string): void;
  clear(): void;
}

/** Options for `server.transaction`. */
export interface TransactionOptions {
  /** More claims for the user, like `actingAs`. */
  readonly claims?: Omit<SqlClaims, "sub" | "act">;
  /** The tenant the blocks in the transaction act in. */
  readonly tenant?: string;
  /** Session settings, a statement timeout or `readOnly`. */
  readonly session?: SessionOptions;
}

export interface ForContextOptions {
  /**
   * Recorded as `act.reason` when the context carries an impersonator. Defaults
   * to `"job"`.
   */
  readonly reason?: string;
  /**
   * Resolves a context's `ticket` into the context the work runs as. Defaults
   * to `ServerOptions.authorization.tickets.subject`.
   */
  readonly ticket?: TicketSubject;
  /**
   * The permission keys the work may use (`*` and `prefix.*` match as in
   * grants). Set as the `bsb_permission_cap` claim, which the access functions
   * check through `better_supabase.cap_allows`, so a key outside the cap is
   * refused even when the user holds it. A cap the context already carries is
   * narrowed, never widened.
   */
  readonly permissions?: readonly string[];
}

/** The header `current_tenant_id()` reads over the Data API. */
export const TENANT_HEADER = "bsb-tenant";

export interface ServerContext<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
  // oxlint-disable-next-line typescript/no-explicit-any -- the generated Database type; `any` keeps the untyped client for callers that don't pass it.
  D = any,
> {
  readonly auth: AuthState<C, P>;
  readonly resolution: AuthResolution<C, P>;
  /**
   * Supabase-js client scoped to the caller (RLS applies). Throws in a support
   * session: Realtime, Storage and Auth would act as the admin.
   */
  readonly supabase: SupabaseClient<D>;
  /** Repositories over PostgREST as the caller. */
  readonly db: Db<M, F, E, SupabaseClient, B>;
  /**
   * Repositories over direct Postgres as the caller, when `postgres` is
   * configured.
   */
  readonly sql: Db<M, F, E, undefined, B> | undefined;
  /** Calls, waves, tables and time for `db` and `sql` together. */
  stats(): DbStats;
  /** Where `db` reads go, when a read URL is configured. */
  readonly replica: ReplicaState | undefined;
  /**
   * `response` with this request's cookies: refreshed session cookies
   * (`resolution.apply`) and, after a write, `__Host-bsb-primary-until`.
   */
  apply(response: Response): Response;
  /**
   * The cookies `apply` would set, for frameworks that write cookies through a
   * cookie store instead of a response (`cookies().set`, `setResponseHeaders`).
   * Read it after the handler ran: a write adds `__Host-bsb-primary-until`.
   */
  cookies(): readonly CookieWrite[];
  /**
   * Set while an admin views the app as another user: `auth`, `db` and `sql`
   * are the target's, and `resolution` stays the admin's.
   */
  readonly support?: ActiveSupport;
  /**
   * Set in a support session, where `ctx.supabase` throws: Storage read as the
   * target, with the file API of `supabase.storage`. Listings, `exists` and
   * `info` run over Postgres as the target; downloads and signed URLs are
   * checked there, then served with the service client. Writes are refused.
   * Needs `SUPABASE_SECRET_KEY`.
   */
  readonly storage?: StorageApi;
  /** `options.credentials`, when the server has one. */
  readonly credentials?: CredentialProvider;
  readonly requestId?: string;
  readonly correlationId?: string;
  /** The approval id the client resumes with (`ServerOptions.approval`). */
  readonly approval?: string;
  /** Work this context's permission checks share (`AuthorizerRuntime.memo`). */
  readonly memo?: RequestMemo;
  /**
   * `sessionCacheKey` of the verified user session
   * (`AuthorizerRuntime.sessionKey`). Unset for API keys, anonymous callers and
   * support sessions.
   */
  readonly sessionKey?: string;
}

export interface ContextOptions {
  readonly refresh?: boolean;
  /**
   * Read the session cookie. Defaults to true; `false` resolves bearer tokens
   * only.
   */
  readonly cookies?: boolean;
  /**
   * Epoch ms until which `db` reads from the primary (the
   * `__Host-bsb-primary-until` cookie).
   */
  readonly pinnedUntil?: number;
  /** Also records this context's calls into a request-wide recorder. */
  readonly stats?: StatsRecorder;
  /** The active tenant, instead of `ServerOptions.tenant`. */
  readonly tenant?: string;
  /**
   * The request's support session, from `support.current()`. `context()` looks
   * it up itself; `contextFromResolution` only uses this.
   */
  readonly support?: ActiveSupport;
  readonly requestId?: string;
  readonly correlationId?: string;
  /**
   * The approval id to resume with, instead of the header in
   * `ServerOptions.approval` (an MCP client's `_meta.approval`).
   */
  readonly approval?: string;
}

/**
 * The repositories `bsb.admin()` returns: a secret-key `Db` with the Auth admin
 * API.
 */
export type AdminDb<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  B = unknown,
> = Db<M, F, E, SupabaseClient, B> & {
  /**
   * `auth.admin` of the secret-key client: create, invite, list, update and
   * delete users. Request repositories have no such handle, since their client
   * holds no secret key.
   */
  readonly $authAdmin: SupabaseClient["auth"]["admin"];
};

/** Options for `resolve(request)`. */
export interface ResolveRequestOptions {
  readonly refresh?: boolean;
  readonly cookies?: boolean;
  readonly verifySession?: boolean;
  /** How a cookie token's session ended, when the app already knows. */
  readonly endedSession?: (token: string) => "ended" | "banned" | undefined;
  /**
   * With `refresh`, refresh a token expiring within this many seconds. Defaults
   * to `auth.leeway`, else 60.
   */
  readonly leeway?: number;
  /** Milliseconds per phase, for `Server-Timing`. */
  readonly onTiming?: (phase: ResolvePhase, ms: number) => void;
  /** Called when a token is verified, not answered by the session memo. */
  readonly onVerify?: () => void;
}

/**
 * A server built by `createServer`, `createHono` or `createNext`, handed to
 * another adapter to share.
 */
export type SharedServer = Pick<
  BetterServer<AnyModels, AnyFunctions, unknown>,
  "env" | "events" | "resolve"
>;

export interface BetterServer<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
  V extends AuthzVersionCache = AuthzVersionCache,
> {
  readonly env: BetterSupabaseEnv;
  /**
   * Opens the JWKS, PostgREST (and read replica), pool and flags connections
   * the first request would wait for, in parallel. Never throws: each step
   * reports its time and whether it worked. Await it in `register()`.
   */
  warm(options?: WarmOptions): Promise<WarmReport>;
  /** The definition's events; adapters pass `events.settled()` to `waitUntil`. */
  readonly events: EventHub;
  resolve(
    request: Request,
    options?: ResolveRequestOptions,
  ): Promise<AuthResolution<C, P>>;
  /**
   * Resolves auth and binds repositories to the caller. Refreshes an expired
   * cookie session only with `refresh: true`; send `ctx.apply(response)`.
   */
  context(
    request: Request,
    options?: ContextOptions,
  ): Promise<ServerContext<M, F, E, C, P, B>>;
  /**
   * The context for a resolution from `resolve(request)`, so one resolution can
   * back several contexts without verifying the token again.
   */
  contextFromResolution(
    resolution: AuthResolution<C, P>,
    request: Request,
    options?: Omit<ContextOptions, "refresh">,
  ): ServerContext<M, F, E, C, P, B>;
  /**
   * The context for an auth state resolved elsewhere (the proxy, a queue
   * message).
   */
  contextFor(
    auth: AuthState<C, P>,
    options?: ContextOptions,
  ): ServerContext<M, F, E, C, P, B>;
  /**
   * A stateless supabase-js client for an auth state, optionally with extra
   * request headers: `createContextClient` from `@supabase/server/core` for a
   * user or anon, `createAdminClient` for a secret key. Without headers, the
   * admin and anon clients are shared.
   */
  contextClient(
    auth: AuthState,
    headers?: Readonly<Record<string, string>>,
  ): SupabaseClient;
  /**
   * Repositories for an auth state (e.g. one resolved by the proxy). With
   * `options.support`, from `support.resolve()` or `support.current()`, they
   * run as the support session's target, like `contextFor(auth, { support
   * }).db`.
   */
  dbFor(
    auth: AuthState,
    context?: RequestContext,
    options?: { readonly support?: ActiveSupport },
  ): Db<M, F, E, SupabaseClient, B>;
  /**
   * Service-role repositories. Bypasses RLS; the actor is `service`. With `as`,
   * every request carries the `x-bsb-actor` header, so the audit log and
   * `track_actor` columns record that user for writes the secret key makes.
   * Only a service caller can set it; the database ignores it for anyone else.
   * `headers` go on every request too, such as the request id and client
   * address the audit log reads, so a write made for a member keeps them.
   */
  admin(
    context?: RequestContext,
    options?: {
      readonly as?: string;
      readonly headers?: Readonly<Record<string, string>>;
      readonly stats?: StatsRecorder;
    },
  ): AdminDb<M, F, E, B>;
  /**
   * What `better-supabase/server/account` reads: `deleteAccount`,
   * `suspendAccount`, `endSessions` and `lastSignIns` take the server as their
   * first argument.
   */
  readonly [ACCOUNT_PARTS]: AccountParts;
  /**
   * Repositories running as a user, with RLS, over direct Postgres. With
   * `impersonation`, the claims carry `act: { kind: "impersonation", sub,
   * reason }`, which the `audit` and `actor` SQL modules record.
   */
  actingAs(
    userId: string,
    claims?: Omit<SqlClaims, "sub" | "act">,
    impersonation?: ImpersonationOptions,
  ): Db<M, F, E, undefined, B>;
  /**
   * Runs `fn` as the user in one Postgres transaction. The `Db` it receives is
   * bound to that transaction, so repository writes and block calls
   * (`db.audit`, `db.$blocks.*`) commit or roll back together, with RLS and the
   * user's claims. A throw rolls back, and so does a returned `Result` that is
   * not ok: the `Result` is still returned. A nested transaction (`$many`) runs
   * in a savepoint. Needs `ServerOptions.postgres`.
   */
  transaction<T>(
    userId: string,
    fn: (db: Db<M, F, E, undefined, B>) => Promise<T>,
    options?: TransactionOptions,
  ): Promise<T>;
  /**
   * Repositories for the user in a recorded context (`job.context`), with RLS,
   * over direct Postgres: `actingAs` with the context's tenant and
   * `ServerOptions.claimsFor`. A delegated token's `client_id`, `scope`,
   * `authorization_details` and `act` chain go back into the claims, so the
   * work stays as narrow as the token that queued it; `claimsFor` can't set
   * them. A context with a `ticket` runs as the context `options.ticket` or
   * `authorization.tickets.subject` resolves it to. Fails with `forbidden` when
   * the actor is not a user, the `act` chain or delegation is malformed, or the
   * ticket has no resolver or is refused; it never falls back to the recorded
   * actor or `admin()`.
   */
  forContext(
    context: RequestContext,
    options?: ForContextOptions,
  ): AsyncResult<Db<M, F, E, undefined, B>>;
  /** Support sessions; every method fails without `ServerOptions.support`. */
  readonly support: SupportApi;
  /** `options.authorizer`, when the server has one, bound to `options.versions`. */
  readonly authorizer: AnyAuthorizer<V> | undefined;
  /** `options.authorization`, when the server has one. */
  readonly authorization: AuthorizationHooks | undefined;
  /** `options.versions`, when the server has one, with its own type. */
  readonly versions: V | undefined;
  /**
   * The verified session of a request, shared by every scope that resolves the
   * same token: the first verifies it, the rest await that verification. `null`
   * for anyone but a signed-in user with a valid token. Never refreshes.
   */
  snapshot(
    request: Request,
    onVerify?: () => void,
  ): Promise<SessionSnapshot<C> | null>;
  /**
   * The context of a session snapshot: stateless clients and the claims, with
   * no cookie access and no network call. The token is never verified again: a
   * snapshot this process didn't build (one that crossed serialization or was
   * built by hand) gets an `invalid` context, so resolve the request again with
   * `context()` or `snapshot()`. An expired snapshot gets a signed-out context,
   * and `null` (no session) an anonymous one.
   */
  contextFromSession(
    snapshot: SessionSnapshot<C> | null,
    options?: ContextOptions,
  ): Promise<ServerContext<M, F, E, C, P, B>>;
  /** The verified-session memo behind `snapshot()`. */
  readonly sessions: ServerSessions<C, P>;
  /**
   * One call for a request's user data: runs the sessions module's
   * `bootstrap_<rpc>` wrapper as the caller, which checks `session_active()`
   * and returns the live authorization version with the app function's data.
   * Calls with the same key share one query per request. A false
   * `sessionActive` evicts the user.
   */
  currentUserFor<T = unknown, S extends ReadSet = ReadSet>(
    request: Request,
    options: CurrentUserCallOptions<S>,
  ): Promise<CurrentUser<C, P, T, ReadSetResult<S>>>;
  /**
   * The context, tenant and permission checks for a request or a snapshot,
   * bound to one authorization version (the bootstrap's when you pass it).
   */
  accessFor(
    source: Request | SessionSnapshot<C> | null,
    options?: AccessForOptions<C, P>,
  ): Promise<Access<ServerContext<M, F, E, C, P, B>, C, P>>;

  /**
   * Evicts the user from the session memo and `versions`. Adapters with a cache
   * layer also invalidate its tags.
   */
  evictSession(userId: string): Promise<void>;
}

export type ServerKeys = keyof BetterServer<AnyModels, AnyFunctions, unknown>;
