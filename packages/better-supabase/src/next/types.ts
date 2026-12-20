import type { StandardSchemaV1 } from "@standard-schema/spec";
import type { NextRequest } from "next/server.js";

import type { CookieScope } from "../auth/session.ts";
import type { SessionSnapshot } from "../auth/snapshot.ts";
import type { AuthSession } from "../auth/view.ts";
import type { PermissionSet } from "../blocks/permissions/permissions-controller.ts";
import type { AuthzVersionCache } from "../core/authorizer.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { ReadSet, ReadSetResult } from "../core/read-set.ts";
import type { FunctionSpec, QuerySpec } from "../core/spec.ts";
import type { StatsPhase, StatsRecorder } from "../core/stats.ts";
import type { TagOptions } from "../core/tags.ts";
import type { CountRunner, LiveCountSeed } from "../realtime/live.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { Access, CurrentUser } from "../server/current-user.ts";
import type {
  ActionParsed,
  ActionResult,
  AuthorizedContext,
  Unwrapped,
} from "../server/kit.ts";
import type {
  AdminDb,
  BetterServer,
  ContextOptions,
  ServerContext,
  ServerOptions,
  SharedServer,
} from "../server/server-types.ts";
import type { SupportStartRequest } from "../server/support.ts";
import type { DbBudget } from "./collector.ts";
import type { RESOURCES_HOST, ResourcesHost } from "./resources.ts";
import type { AUTH_FLOWS_HOST, AuthFlowDeps } from "./sign-in.ts";
import type {
  ActionMapper,
  ActionOptions,
  BoundOptions,
  BoundOutput,
  BoundSchema,
  NextActionMethods,
} from "./types-actions.ts";
import type {
  ProxyOptions,
  SignedInCurrentUser,
  SupportStarted,
} from "./types-auth.ts";
import type {
  CachedOptions,
  CurrentUserOptions,
  DurableCachedFunction,
  DurableCachedOptions,
  NextDurableCacheOptions,
  PublicCachedOptions,
  RemoteCacheKey,
  RemoteOptions,
  RevalidateProfile,
  SessionHandle,
} from "./types-cache.ts";
import type {
  NextCachedCtx,
  NextDefinition,
  NextResourceCtx,
  NextServerCtx,
} from "./types-definition.ts";
import type { NextRecordMethods } from "./types-records.ts";
import type {
  NextRootParams,
  NextRouteMethods,
  NextTenants,
  ScopeCallOptions,
  ScopeOptions,
  TenantRecord,
  TenantRef,
} from "./types-routes.ts";
import type { GateUser } from "./user.ts";

export type { Access, CurrentUser } from "../server/current-user.ts";

export type {
  ActionMapper,
  ActionOptions,
  BlockActionParams,
  BoundOptions,
  BoundOutput,
  BoundSchema,
  NextActions,
} from "./types-actions.ts";

export type {
  EmailRedirect,
  ExchangeCodeParams,
  MfaVerification,
  ProxyOptions,
  RequireAalOptions,
  ResendParams,
  ResetPasswordParams,
  SignedIn,
  SignedInCurrentUser,
  SignInCredentials,
  SignInOptions,
  SignInWithOAuthParams,
  SignInWithOtpParams,
  SignOutParams,
  SignUpParams,
  SupportStarted,
  VerifyOtpParams,
  VerifySessionOptions,
} from "./types-auth.ts";

export type {
  CachedLife,
  CachedOptions,
  CachedStage,
  CacheScope,
  CacheShare,
  CurrentUserOptions,
  DurableCachedFunction,
  DurableCachedOptions,
  DurableCachedServed,
  DurableReadsOptions,
  NextCacheOptions,
  NextDurableCacheOptions,
  PrivateCachedOptions,
  PublicCachedOptions,
  RemoteCacheKey,
  RemoteCachedOptions,
  RemoteOptions,
  RevalidateProfile,
  SessionHandle,
} from "./types-cache.ts";

export type {
  NextRootParams,
  NextTenants,
  RequireOptions,
  RouteOptions,
  RouteSectionOutput,
  ScopeCallOptions,
  ScopeOptions,
  TenantRecord,
  TenantRef,
  TypedRouteInput,
  TypedRouteOptions,
} from "./types-routes.ts";

export interface NextOptions extends ServerOptions {
  /**
   * An existing server, such as the one `createHono` returned, so both
   * frameworks share one `createServer`. The server options are then ignored.
   */
  readonly server?: SharedServer;
  /** Invalidate `tagFor(table)` cache tags after mutations. Defaults to true. */
  readonly cacheTags?: boolean;
  /**
   * Include internal error messages in Problem Details. Defaults to development
   * only.
   */
  readonly exposeErrors?: boolean;
  /** Per-request database call counts. See the Budget docs. */
  readonly debug?: NextDebugOptions;
  /**
   * Cookie scopes (`domain`, `path`) earlier deploys wrote the session at.
   * `signOut` also expires the session cookie at each of them. Never list the
   * current scope.
   */
  readonly cookieScopes?: readonly CookieScope[];
  /**
   * The getters from `next/root-params`, for `bsb.locale()`, `bsb.brand()` and
   * `bsb.tenant()`. Without `tenant` in the options, the context takes the
   * tenant from `rootParams.tenant`.
   *
   * ```ts
   * import * as rootParams from "next/root-params";
   * export const bsb = createNext(betterSupabase, { rootParams });
   * ```
   */
  readonly rootParams?: NextRootParams;
  /**
   * How `bsb.tenant(ref)` and `bsb.activeTenant()` find the tenant record: `by`
   * is the kind a plain string ref is read as (default `id`), and `resolve` has
   * one function per kind. A resolver returns the record (it needs an `id`) or
   * `null` for an unknown tenant, which ends the render with `notFound()`.
   *
   * ```ts
   * createNext(betterSupabase, {
   *   rootParams,
   *   tenants: {
   *     by: "slug",
   *     resolve: { slug: (slug) => getOrganizationBySlug(slug) },
   *   },
   * });
   * ```
   */
  readonly tenants?: NextTenants;
  /**
   * The caller's keys in the active tenant from a source that costs no database
   * call, such as the token's `permissions` claim or the shell's bootstrap
   * entry. `bsb.record(...).get()` and `recordListServer` use it for their
   * `can` flags and call `my_permissions` only when it returns `undefined` or
   * `null`. The keys must be the full set: a set that omits a key the record
   * type checks denies it.
   */
  readonly heldPermissions?: () => Promise<PermissionSet | null | undefined>;
  /**
   * In development, warns when one render waits on more sequential database
   * round trips than this, and names the fix: load the page's data in one read
   * set. Defaults to 4; `false` turns the warning off. It needs the proxy,
   * which forwards the request id the totals are kept under.
   */
  readonly devRoundTripBudget?: number | false;
  /** Where `bsb.durableCached()` keeps its entries. */
  readonly durableCache?: NextDurableCacheOptions;
}

export interface NextDebugOptions {
  /** Collect outside development too, e.g. for e2e runs against `next start`. */
  readonly enabled?: boolean;
  /**
   * Header with `calls;waves;ms` on route handler responses. Defaults to
   * `x-bsb-db-calls`.
   */
  readonly header?: string;
  /** Warns in development when one render goes over it. */
  readonly budget?: DbBudget;
  /** Where `bsb.debugRoute()` is mounted. Defaults to `/api/bsb-stats`. */
  readonly route?: string;
  /**
   * Reports the process's first request: the time `better-supabase/next` took
   * to evaluate, when it was ready, and the first `createNext`, `warm()`,
   * `getClaims` and query. The stats header gets a `cold=` field while a step
   * is new, and the first query logs one `bsb.cold` line.
   */
  readonly coldStart?: boolean;
  /**
   * Logs one `bsb.request` line per request once its response is done: the
   * calls, waves and time, and the slowest calls with their wave. Use it where
   * the stats header never reaches the browser, such as a page whose shell
   * comes from the CDN, and search the platform's logs by the request id.
   * `true` logs every request that made a call; `slowMs` only those whose calls
   * took longer, and `slowest` sets how many calls the line names (3).
   */
  readonly log?:
    | boolean
    | { readonly slowMs?: number; readonly slowest?: number };
}

/**
 * What `bsb.withContext(factory)` returns: `cached`, `getAccess` and `action`
 * with the factory's context merged in.
 */
export interface ContextualNext<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  P,
  Ref,
  B,
  D,
  X,
> {
  cached: (
    options?: CachedOptions<Extract<keyof M, string>>,
  ) => Promise<NextCachedCtx<NextDefinition<M, F, E, C, P, B, D>> & X>;
  getAccess: (
    source?: CurrentUser<C, P> | SessionSnapshot<C> | null,
    options?: { readonly key?: RemoteCacheKey },
  ) => Promise<
    Access<NextServerCtx<NextDefinition<M, F, E, C, P, B, D>> & X, C, P, Ref>
  >;
  action: <
    S extends StandardSchemaV1 | undefined,
    T,
    R extends boolean = false,
    Bd extends BoundSchema | undefined = undefined,
    O = Unwrapped<Awaited<T>>,
  >(
    options: ActionOptions<
      S,
      C,
      P,
      R,
      Ref,
      NextResourceCtx<NextDefinition<M, F, E, C, P, B, D>>,
      Bd
    >,
    fn: (
      input: ActionParsed<S>,
      ctx: NextServerCtx<NextDefinition<M, F, E, C, P, B, D>> &
        AuthorizedContext<C, P, R> &
        X,
      bound: BoundOutput<Bd>,
    ) => Promise<T> | T,
    map?: ActionMapper<Unwrapped<Awaited<T>>, O>,
  ) => (...args: BoundOptions<Bd, S>) => Promise<ActionResult<O>>;
}

export interface BetterNext<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  Ref = string,
  B = unknown,
  V extends AuthzVersionCache = AuthzVersionCache,
  // oxlint-disable-next-line typescript/no-explicit-any -- as ServerContext
  D = any,
  /** What `NextOptions.actions.envelope` adds to every action's outcome. */
  Ex = unknown,
>
  extends
    BetterServer<M, F, E, C, P, B, V>,
    NextActionMethods<NextDefinition<M, F, E, C, P, B, D>, Ref, Ex>,
    NextRouteMethods<NextDefinition<M, F, E, C, P, B, D>, Ref>,
    NextRecordMethods {
  /** `proxy.ts`: refreshes sessions for page loads and server actions. */
  proxy(request: NextRequest, options?: ProxyOptions<C, P>): Promise<Response>;
  /**
   * The caller's context. Without a request (Server Components, actions) it
   * reads the incoming headers and is memoized per request and tenant.
   *
   * ```ts
   * const { db } = await bsb.context({ tenant: organizationId });
   * ```
   */
  context(options?: ScopeOptions): Promise<ServerContext<M, F, E, C, P, B, D>>;
  context(
    request: Request | undefined,
    options?: ContextOptions,
  ): Promise<ServerContext<M, F, E, C, P, B, D>>;
  /**
   * The verified caller as serializable data (no token, no clients), memoized
   * per request: the server-side counterpart of supabase-js `getClaims()`,
   * never of `getSession()`. Wrap it in a `'use cache: private'` function with
   * Cache Components and pass the promise to `<SessionProvider>`.
   */
  claims(): Promise<AuthSession<C, P>>;
  /**
   * The verified claims of the incoming request, shared by every cache scope of
   * the render: the first scope verifies the token and the others await that
   * verification, so ten `'use cache: private'` islands verify once. It awaits
   * `cookies()` before reading the clock, so it is safe in a private cache and
   * outside one. `null` for anyone but a signed-in user. Pass the snapshot to
   * `contextFromSession()` inside an island.
   *
   * ```tsx
   * async function Island() {
   *   "use cache: private";
   *   const session = await bsb.getClaims();
   *   const { db } = await bsb.contextFromSession(session);
   * }
   * ```
   */
  getClaims(): Promise<SessionSnapshot<C> | null>;
  /**
   * The context of a session snapshot from `getClaims()`, without reading the
   * request or verifying the token again. A snapshot this process didn't build
   * (one that crossed serialization or was built by hand) gets an `invalid`
   * context, so call `getClaims()` again in the scope that needs it.
   */
  contextFromSession(
    snapshot: SessionSnapshot<C> | null,
    options?: ContextOptions,
  ): Promise<ServerContext<M, F, E, C, P, B, D>>;
  /**
   * First statement of an app-authored cache function: sets `cacheLife`
   * (`stale` 300 unless `life` says otherwise), tags the entry
   * `bsb:session:<user id>` and `bsb:session-id:<session id>` plus `tags`, and
   * returns the caller's context plus `session`. In `'use cache: private'` it
   * reads the request's session; in `'use cache: remote'` pass `{ scope:
   * "remote", key }` with the key `bsb.remote()` handed the function.
   *
   * ```ts
   * async function getCustomers() {
   *   "use cache: private";
   *   const { db } = await bsb.cached();
   *   return db.customers.list().orThrow();
   * }
   * ```
   */
  cached(
    options?: CachedOptions<Extract<keyof M, string>>,
  ): Promise<CachedContext<M, F, E, C, P, B, D>>;
  /**
   * First statement of a plain `"use cache"` function: sets `cacheLife` (the
   * shared defaults, `stale` 300, `revalidate` 300 and `expire` 3600, unless
   * `life` says otherwise), tags the entry with its `tables` and `id`, and
   * returns an anonymous context. Its reads run as the `anon` role, so row
   * level security decides what every visitor may see, instead of the service
   * role of `bsb.admin()`. It never reads the request, which `"use cache"`
   * forbids, so a signed-in caller gets the same rows as a visitor.
   *
   * ```ts
   * async function getPlans() {
   *   "use cache";
   *   const { db } = await bsb.public({ tables: ["plans"] });
   *   return db.plans.list().orThrow();
   * }
   * ```
   */
  public(
    options?: PublicCachedOptions<Extract<keyof M, string>>,
  ): Promise<CachedContext<M, F, E, C, P, B, D>>;
  /**
   * The signed-in user as plain data (`id`, `email`, `name`, `organizationId`),
   * never the token or the session, or `null` for anyone else. Call it inside a
   * `"use cache: private"` function: it sets `cacheLife({ stale: 300 })` and
   * the session tags like `bsb.cached()`, so the user rides in the App Shell.
   *
   * ```ts
   * export async function getUser() {
   *   "use cache: private";
   *   return bsb.user();
   * }
   * ```
   */
  user(): Promise<GateUser | null>;
  /**
   * Parks the request's verified session until the response is sent and returns
   * its serializable handle. Pass the handle to a `'use cache: private'`
   * function and to `bsb.cached({ session: handle })`: the scope resolves the
   * session from the handle, so it reads no cookie, header or token and runs no
   * verification. Without a handle (or after the response) the scope reads the
   * request's session as before. The handle names the user, session, tenant and
   * authorization version, never the token, so it is a sound cache key part.
   *
   * ```ts
   * const session = await bsb.sessionHandle();
   * <Customers session={session} />;
   *
   * async function Customers({ session }: { session: SessionHandle }) {
   *   "use cache: private";
   *   const { db } = await bsb.cached({ session });
   * }
   * ```
   */
  sessionHandle(options?: { readonly tenant?: string }): Promise<SessionHandle>;
  /**
   * Wraps a `'use cache: remote'` function so it can read as the caller: it
   * verifies the session outside the boundary (a memo hit), hands the token
   * over for the call, and passes the serializable key parts first. The token
   * is never a key part, so a rotation keeps the entry.
   *
   * ```ts
   * export const getReport = bsb.remote(async (key, year: number) => {
   *   "use cache: remote";
   *   const { db } = await bsb.cached({
   *     scope: "remote",
   *     key,
   *     tables: ["invoices"],
   *   });
   *   return db.invoices.list({ where: { year } }).orThrow();
   * });
   * ```
   */
  remote<A extends readonly unknown[], R>(
    fn: (key: RemoteCacheKey, ...args: A) => Promise<R>,
    options?: RemoteOptions<C, A>,
  ): (...args: A) => Promise<R>;
  /**
   * Keeps a read in a store across requests and deploys. The function runs as
   * the caller, under RLS; each user (with their tenant and authorization
   * version) has their own entry. A write to one of `tables` expires it, and a
   * stale entry is served while one call refreshes it. The value goes through
   * JSON. Inside `"use cache: private"` the entry's tags and life also apply to
   * the enclosing entry.
   *
   * ```ts
   * export const openInvoices = bsb.durableCached(
   *   (ctx, customerId: string) =>
   *     ctx.db.invoices.list({ where: { customerId, status: "open" } }),
   *   { name: "open-invoices", tables: ["invoices"] },
   * );
   * ```
   */
  durableCached<A extends readonly unknown[], R>(
    fn: (ctx: ServerContext<M, F, E, C, P, B, D>, ...args: A) => Promise<R>,
    options: DurableCachedOptions<Extract<keyof M, string>, A>,
  ): DurableCachedFunction<A, R>;
  /**
   * A fetch that counts each PostgREST, RPC, Storage and Edge Function call in
   * the current request's debug stats. Pass it to a Supabase client the app
   * builds itself, whose calls the request stats can't see otherwise. Without
   * `debug` it returns `fetch` unchanged; outside a request it sends the call
   * without recording it.
   *
   * ```ts
   * const client = createClient(url, key, {
   *   global: { fetch: bsb.statsFetch(fetch) },
   * });
   * ```
   */
  statsFetch(fetch?: typeof globalThis.fetch): typeof globalThis.fetch;
  /**
   * Expires `tags` in Next's cache (`updateTag` in a Server Action,
   * `revalidateTag` in a Route Handler) and in the durable cache store, and
   * resolves once the store has them, so another instance's next
   * `bsb.durableCached()` read misses. Use it where you wrote `updateTag` or
   * `revalidateTag` next to a `bsb.durableCached()` read: those calls alone
   * leave the durable cache entry in place. Both calls count in the request's
   * `tagCalls` and `expiredTags`.
   *
   * @example
   *   await bsb.expireTags(["bsb:notes", `bsb:notes@${tenantId}`]);
   */
  expireTags(
    tags: readonly string[],
    options?: {
      readonly revalidate?: RevalidateProfile;
      readonly refresh?: boolean;
    },
  ): Promise<void>;
  /**
   * Marks the database calls `run` starts as `phase` in the request's stats and
   * trace, so a wrapper (an authorization check, a write) shows its own share.
   * Calls in `bsb.action` are `action` unless a wrapper inside says otherwise.
   * Without debug it only runs `run`.
   *
   * @example
   *   const allowed = await bsb.phase("authorization", () =>
   *     can(user, "edit"),
   *   );
   */
  phase<T>(phase: StatsPhase, run: () => Promise<T>): Promise<T>;
  /**
   * One call for a page's user data: runs the sessions module's
   * `bootstrap_<rpc>` wrapper, which checks `session_active()` and returns the
   * caller's authorization version with the app function's data. Call it as the
   * first statement of a cache function, like `bsb.cached()`; React's `cache()`
   * runs the call once per request and key. A `false` `sessionActive` evicts
   * the user's entries and redirects to `redirect` when it is set.
   */
  currentUser<T = unknown, S extends ReadSet = ReadSet>(
    options: CurrentUserOptions<Extract<keyof M, string>, S> & {
      readonly require: "user";
    },
  ): Promise<SignedInCurrentUser<C, P, T, ReadSetResult<S>>>;
  currentUser<T = unknown, S extends ReadSet = ReadSet>(
    options: CurrentUserOptions<Extract<keyof M, string>, S>,
  ): Promise<CurrentUser<C, P, T, ReadSetResult<S>>>;
  /**
   * The context, tenant and permission checks for a bootstrap result (or a
   * snapshot), bound to its authorization version, so islands stop rebuilding
   * their context one by one. In a remote scope pass the key.
   */
  getAccess(
    source?: CurrentUser<C, P> | SessionSnapshot<C> | null,
    options?: { readonly key?: RemoteCacheKey },
  ): Promise<Access<ServerContext<M, F, E, C, P, B, D>, C, P, Ref>>;
  /**
   * The same `cached()`, `getAccess()` and `action()`, handing back the app's
   * own context: `factory(session, base)` runs once per scope, from the session
   * the library already read, and its result merges into the context. The
   * factory may be async: each call awaits it, and concurrent calls share one
   * run.
   *
   * ```ts
   * export const app = bsb.withContext((session, base) => ({
   *   organizationId: base.tenant,
   *   isAdmin:
   *     session.kind === "user" && session.claims.app_role === "admin",
   * }));
   *
   * export const rename = app.action(
   *   { input: Rename },
   *   (input, ctx) => ctx.isAdmin,
   * );
   * ```
   */
  withContext<X extends object>(
    factory: (
      session: AuthSession<C, P>,
      base: ServerContext<M, F, E, C, P, B, D>,
    ) => Promise<X> | X,
  ): ContextualNext<M, F, E, C, P, Ref, B, D, X>;
  /** `rootParams.locale()`, or `undefined` without one or outside a render. */
  locale(): Promise<string | undefined>;
  /** `rootParams.brand()`, or `undefined` without one or outside a render. */
  brand(): Promise<string | undefined>;
  /**
   * Without arguments: `rootParams.tenant()`, or `undefined` without one or
   * outside a render.
   *
   * With a ref: the scope for a cached read, for a signed-in member of that
   * tenant. The ref is resolved through `NextOptions.tenants`, the caller's
   * membership and `permission` are checked, and a refusal ends the render with
   * `unauthorized()`, `notFound()` or `forbidden()` (ADR 1252), so the read has
   * no `null` ladder. `options` are those of `bsb.cached()`.
   *
   * ```ts
   * export const getAgendaItem = cache(async (org: string, id: string) => {
   *   "use cache: private";
   *   const { db } = await bsb.tenant(org, permissions.agenda.read, {
   *     tables: ["agenda_items"],
   *   });
   *   return await db.agendaItems.get(id).orNull();
   * });
   * ```
   */
  tenant(): Promise<string | undefined>;
  tenant(
    ref: TenantRef,
    permission?: Ref,
    options?: ScopeCallOptions<Extract<keyof M, string>>,
  ): Promise<TenantScope<M, F, E, C, P, B, D, Ref>>;
  /**
   * `bsb.tenant(ref, ...)` for the tenant `rootParams.tenant` names. Pass the
   * tenant as an argument of your cached function when the root param is not
   * readable there (a Server Action, a cache key).
   */
  activeTenant(
    permission?: Ref,
    options?: ScopeCallOptions<Extract<keyof M, string>>,
  ): Promise<TenantScope<M, F, E, C, P, B, D, Ref>>;
  /**
   * Checks the caller's membership and `permission` in the tenant `ref` names,
   * outside any cache, then returns `read(tenant)`. Make `read` a `"use cache"`
   * function of the tenant: reference data costs one database read per tenant
   * instead of one per user, and a caller who fails the check never reaches it.
   * A refusal ends the render like `bsb.tenant()` (ADR 1255).
   *
   * ```ts
   * async function readRoles(tenantId: string) {
   *   "use cache";
   *   cacheTag(`roles@${tenantId}`);
   *   return bsb.admin().roles.list({ where: { tenantId } }).orThrow();
   * }
   *
   * export const getRoles = (org: string) =>
   *   bsb.shared(org, permissions.roles.read, (t) => readRoles(t.id));
   * ```
   */
  shared<T>(
    ref: TenantRef,
    permission: Ref | undefined,
    read: (tenant: TenantRecord) => Promise<T>,
  ): Promise<T>;
  /**
   * The cached context for a signed-in caller without a tenant: `db`,
   * `session`, `user` and `can`. A caller without a session ends the render
   * with `unauthorized()`, one without `permission` with `forbidden()`.
   */
  auth(
    permission?: Ref,
    options?: ScopeCallOptions<Extract<keyof M, string>>,
  ): Promise<AuthScope<M, F, E, C, P, B, D, Ref>>;
  /**
   * `NextOptions.heldPermissions`, which record servers read before they ask
   * the database for the caller's keys.
   */
  readonly heldPermissions:
    | (() => Promise<PermissionSet | null | undefined>)
    | undefined;
  /**
   * Service-role repositories, like `bsb.admin()`. With `request` (the one a
   * route handler or proxy hook received) its calls count as admin calls in
   * that request's totals, so the dev budget and `expectDbBudget` see them.
   */
  admin(
    context?: RequestContext,
    options?: {
      readonly as?: string;
      readonly stats?: StatsRecorder;
      readonly request?: Request;
    },
  ): AdminDb<M, F, E, B>;
  /**
   * Drops every `bsb.cached()` entry of a user, e.g. after a role change, and
   * the entries tagged with `tags` (such as a permission snapshot's tag). In a
   * Server Action it also re-renders the caller's page, so no `refresh()` is
   * needed. It reaches server caches and the caller's router only: another
   * user's browser keeps its `'use cache: private'` entries until they go stale
   * or that user's token changes. It also evicts the user from the session memo
   * and the authorization version cache.
   */
  evictSession(
    userId: string,
    options?: { readonly tags?: readonly string[] },
  ): Promise<void>;
  /**
   * A Server Action for `<SessionProvider onAuthzChange>`: drops the caller's
   * own cached entries (the session and session id tags, plus the authorization
   * provider's `sessionTags`) after the browser refreshed its token, and evicts
   * them from the authorization version cache. Re-export it from a `"use
   * server"` file. A signed-out caller is a no-op.
   */
  refreshSessionCache(): Promise<void>;
  /**
   * Counts on the server and returns a serializable seed for
   * `useLiveCount(seed)`, so the badge renders with a number and the client
   * only refetches on changes. Pass `db` inside `'use cache: private'` (from
   * `bsb.cached()`); otherwise it uses `bsb.context()`. A failed count gives
   * `count: null` instead of throwing.
   */
  liveCount<T extends Extract<keyof M, string>>(
    spec: QuerySpec<T, "count", number>,
    db?: CountRunner,
  ): Promise<LiveCountSeed<T>>;
  /**
   * What `createResources(bsb)` from `better-supabase/next/resources` reads. It
   * is not an API of its own.
   */
  readonly [RESOURCES_HOST]: ResourcesHost<
    M,
    unknown,
    F,
    E,
    Ref,
    ServerContext<M, F, E, C, P, B, D>["db"]
  >;
  /**
   * Tags the current `"use cache"` scope with a table (and row) tag. With a
   * `tenant`, mutations in other tenants leave the entry cached.
   */
  tag(
    table: Extract<keyof M, string>,
    id?: string | number,
    options?: TagOptions,
  ): void;
  /**
   * Tags the current `"use cache"` scope with every table the specs (or a read
   * set) read, plus the row of each `get`, so any mutation that changes one
   * revalidates it.
   */
  tags(
    target:
      | QuerySpec<Extract<keyof M, string>>
      | readonly QuerySpec<Extract<keyof M, string>>[]
      | FunctionSpec
      | readonly (QuerySpec<Extract<keyof M, string>> | FunctionSpec)[]
      | ReadSet,
    options?: TagOptions,
  ): void;
  /**
   * GET handler serving a request's database totals (`?id=<request id>`) for
   * `expectDbBudget`. Answers 404 unless `debug` is on.
   */
  debugRoute(): (request: Request) => Promise<Response>;
  /**
   * Keeps `work` running after the response through Next's `after()`. Pass it
   * as a block's `kick.waitUntil`. Outside a request it logs a warning and the
   * work still runs.
   */
  waitUntil(work: Promise<unknown>): void;
  /**
   * Starts a support session for the signed-in admin and sets its cookie, so
   * the admin's next requests render as the target. Call it from a server
   * action.
   */
  startSupport(
    request: SupportStartRequest,
  ): Promise<ActionResult<SupportStarted>>;
  /**
   * Ends the admin's support session and clears its cookie. Call it from a
   * server action.
   */
  stopSupport(): Promise<ActionResult<{ readonly ended: boolean }>>;
  /**
   * What `createAuthFlows(bsb)` from `better-supabase/next/sign-in` reads. It
   * is not an API of its own.
   */
  readonly [AUTH_FLOWS_HOST]: AuthFlowDeps<C, P>;
}

/** What `bsb.auth()` returns: the cached context plus the caller. */
export type AuthScope<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  P,
  B,
  D,
  Ref,
> = CachedContext<M, F, E, C, P, B, D> & {
  /** The signed-in user. */
  readonly user: Extract<AuthSession<C, P>, { kind: "user" }>["user"];
  /** Whether the caller holds `permission` in the scope's tenant. */
  can(permission: Ref): Promise<boolean>;
};

/** What `bsb.tenant(ref)` and `bsb.activeTenant()` return. */
export type TenantScope<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  P,
  B,
  D,
  Ref,
> = AuthScope<M, F, E, C, P, B, D, Ref> & {
  /** The record the app's resolver returned. */
  readonly tenant: TenantRecord;
  /** Whether the permission check passed; `true` when none was asked for. */
  readonly granted: true;
};

export type CachedContext<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
  // oxlint-disable-next-line typescript/no-explicit-any -- as ServerContext
  D = any,
> = ServerContext<M, F, E, C, P, B, D> & {
  readonly session: AuthSession<C, P>;
};
