import { io } from "next/cache.js";
import { cookies } from "next/headers.js";

import type { SessionSnapshot } from "../auth/snapshot.ts";
import type { AuthSession } from "../auth/view.ts";
import type {
  AnyAuthorizer,
  AuthzVersionCache,
  PermissionRef,
} from "../core/authorizer.ts";
import type { BetterSupabase } from "../core/define.ts";
import type { ReadSet, ReadSetResult } from "../core/read-set.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { CurrentUserRow } from "../server/current-user.ts";
import type { ActionResult, Unwrapped } from "../server/kit.ts";
import type { Settled } from "../server/respond.ts";
import type {
  BetterServer,
  ContextOptions,
  ServerContext,
} from "../server/server-types.ts";
import type { AuthFlowDeps } from "./sign-in.ts";
import type {
  CurrentUser,
  CurrentUserOptions,
  BetterNext,
  CachedOptions,
  CacheScope,
  NextActions,
  NextOptions,
  RouteOptions,
  ScopeOptions,
} from "./types.ts";

import { markSessionEnded } from "../auth/ended-sessions.ts";
import { endTokenSession } from "../auth/session-checks.ts";
import { isSessionSnapshot, snapshotOf } from "../auth/snapshot.ts";
import { SUPPORT_COOKIE, supportCookieMaxAge } from "../auth/support-cookie.ts";
import { toSession } from "../auth/view.ts";
import { decodeJwtPayload } from "../core/base64.ts";
import { claimsOf } from "../core/claims.ts";
import { coldRecord, recordCold } from "../core/cold-start.ts";
import { dbError } from "../core/errors.ts";
import { isList } from "../core/guards.ts";
import { isReadSet, readSetTables } from "../core/read-set.ts";
import { isFunctionSpec, isQuerySpec } from "../core/spec.ts";
import { validate } from "../core/standard.ts";
import { byteSizeOf } from "../core/stats.ts";
import { ACCOUNT_PARTS } from "../server/account-parts.ts";
import { adapterBase } from "../server/adapter-base.ts";
import { bearerRequest, handle } from "../server/adapter.ts";
import {
  accessOf,
  currentUserSchema,
  currentUserWith,
  mapCurrentUserMemo,
} from "../server/current-user.ts";
import { withExtra } from "../server/extra.ts";
import { requireCaller, formDataObject } from "../server/kit.ts";
import { guard, settle } from "../server/respond.ts";
import { createServer, extendServer } from "../server/server.ts";
import {
  shareRefusalLogger,
  sharedFunctionsOf,
  sharedReader,
  tenantShareFor,
} from "../server/tenant-share.ts";
import {
  blockActionOf,
  validateBound,
  withReadSetTables,
} from "./action-bound.ts";
import {
  adoptValue,
  applyActionEffects,
  finishOutcome,
  firstRefusal,
  writeContextCookies,
} from "./action-effects.ts";
import {
  actionClaim,
  settleOnce,
  splitIdempotencyKey,
} from "./action-idempotency.ts";
import { actionChecks, permissionScope } from "./action-permission.ts";
import { applyCacheTags } from "./cache-tags.ts";
import {
  invalidateAll,
  nextCache,
  nextCacheAttached,
  onTagCalls,
  recordTags,
  supportTag,
  tableTags,
  tagCallCollectors,
} from "./cache.ts";
import { timeFirst } from "./cold-start.ts";
import { debugRoute, logActionStats, requestIdOf } from "./collector.ts";
import { interrupt, rethrowNextControlFlow } from "./control-flow.ts";
import { durableCacheBinding, durableStore } from "./durable-cache.ts";
import { applyCacheEntry, awaitStage, endCurrentUser } from "./entry.ts";
import { incomingRequest } from "./incoming-request.ts";
import { plainRouteOf } from "./plain-route.ts";
import { proxyHandler } from "./proxy-handler.ts";
import { proxyRuntime } from "./proxy-runtime.ts";
import { recordAtServer, recordServer } from "./record.ts";
import { handOff, noteFill, takeHandoff } from "./remote-handoff.ts";
import { remoteKeyOf } from "./remote-key.ts";
import { requestScope, rootParam } from "./request-context.ts";
import { requestCache } from "./request-memo.ts";
import { requestRecording } from "./request-recording.ts";
import { adminForRequest } from "./request-stats.ts";
import { RESOURCES_HOST } from "./resources.ts";
import { routeOverloads } from "./route-overloads.ts";
import { scopeMembers } from "./scope.ts";
import { cacheKeyOf, parkUntilResponseEnds } from "./session-handle.ts";
import {
  refreshCallerCache,
  sessionEviction,
  userSessionTags,
} from "./session-tags.ts";
import { AUTH_FLOWS_HOST } from "./sign-in.ts";
import { taintedAdmin } from "./taint.ts";
import { gateUserOf } from "./user.ts";
import { withContextFactory } from "./with-context.ts";

// oxlint-disable-next-line react-doctor/no-impure-call-at-module-scope -- the mark records when the module evaluates, once per process.
coldRecord().timings.evalEnd ??= performance.now();

type Options<A, V, Ex> = NextOptions & {
  readonly authorizer?: A;
  readonly versions?: V;
  readonly actions?: NextActions<Ex>;
};

/** The request and write path shared by both Next.js factories. */
function actionRuntime<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C,
  P,
  A extends AnyAuthorizer<V> | undefined,
  B,
  V extends AuthzVersionCache,
  Ex,
>(
  betterSupabase: BetterSupabase<M, D, F, E, C, P, B>,
  options: Options<A, V, Ex>,
  serves: boolean,
) {
  // SAFETY: a shared server was built from the same BetterSupabase, so its type parameters match.
  const base =
    (options.server as BetterServer<M, F, E, C, P, B, V> | undefined) ??
    createServer(betterSupabase, options);

  const { events } = betterSupabase;

  if (options.cacheTags !== false && !nextCacheAttached.has(events)) {
    nextCacheAttached.add(events);
    betterSupabase.cache(nextCache());
  }

  const proxy = proxyRuntime(betterSupabase, options, { serves });
  const { collector } = proxy;

  const recording = requestRecording(collector);

  const statsFor = (request: Request): ContextOptions =>
    recording.statsForId(collector && requestIdOf(request.headers));

  const recordTagCalls = (calls: number, tags: readonly string[]): void => {
    recording.recordOn(undefined, (recorder) => {
      recorder.tagCalls(calls, tags);
    });
  };

  if (collector && !tagCallCollectors.has(collector)) {
    tagCallCollectors.add(collector);
    onTagCalls(recordTagCalls);
  }

  const store = durableStore(
    betterSupabase,
    options.durableCache,
    recordTagCalls,
  );

  // A writer process (a route handler, API service or action-only bundle) may
  // never open the store for a read. Attach its mutation listener before the
  // first repository write.
  if (options.durableCache?.store) {
    store.attach(options.durableCache.store);
  }

  /** Expires `tags` in Next.js and in the durable cache store. */
  const invalidate = async (
    tags: readonly string[],
    invalidateOptions?: { readonly refresh?: boolean },
  ): Promise<void> => {
    invalidateAll(tags);

    if (tags.length === 0 || !store.current()) {
      return;
    }

    const pending = store.expireTags(tags);

    if (invalidateOptions?.refresh === false) {
      proxy.waitUntil(pending);

      return;
    }

    await pending;
  };

  const userTags = (userId: string): readonly string[] =>
    userSessionTags(base.authorization, userId);

  const evictSession = sessionEviction(invalidate, userTags, base);

  const scope = requestScope(
    base,
    options,
    claimsOf(betterSupabase.meta).tenant,
    statsFor,
  );

  const actions: Pick<
    BetterNext<M, F, E, C, P, PermissionRef<A>, B, V>,
    "action" | "blockAction"
  > = {
    action(actionOptions, fn, mapData) {
      type Out = ActionResult<Unwrapped<Awaited<ReturnType<typeof fn>>>>;

      const mapped = (o: Out): Promise<Out> =>
        finishOutcome(o, actionOptions.result, options.actions?.envelope);

      const run = async (...args: unknown[]) => {
        const [input, idempotencyKey] = splitIdempotencyKey(args.at(-1));
        const boundArgs = actionOptions.bound ? args.slice(0, -1) : [];

        // With a per-input tenant the context waits for the input, so the
        // guard reads the verified caller instead of building a context for
        // `NextOptions.tenant` it would throw away. Support sessions swap the
        // caller in the context, so they keep the context's view.
        const early =
          actionOptions.tenant && !options.support
            ? undefined
            : await scope.current();

        const denied = guard(
          early?.auth ?? (await scope.incoming()).resolution.auth,
          actionOptions.allow,
          actionOptions.aal,
          actionOptions.scopes,
        );

        if (denied) {
          return mapped({ ok: false, data: null, error: denied });
        }

        const boundCheck = await validateBound(actionOptions.bound, boundArgs);

        if (!boundCheck.ok) {
          return mapped({ ok: false, data: null, error: boundCheck.error });
        }

        const bound = boundCheck.data;

        let parsed: unknown =
          input instanceof FormData ? formDataObject(input) : input;

        if (actionOptions.input) {
          const checked = await validate(actionOptions.input, parsed, "input");

          if (!checked.ok) {
            return mapped({ ok: false, data: null, error: checked.error });
          }

          parsed = checked.data;
        }

        // SAFETY: parsed is the validated input, or the raw input when the
        // action has no schema.
        const tenant = actionOptions.tenant?.(parsed as never, bound as never);

        const ctx =
          tenant === undefined
            ? (early ?? (await scope.current()))
            : await scope.current(tenant);

        const checks = await actionChecks(actionOptions, parsed, () =>
          permissionScope(ctx, toSession(ctx.auth), scope.tenantFor, bound),
        );

        // SAFETY: as above, parsed is the action's input.
        const caller =
          "kind" in checks
            ? checks
            : await scope.authorizeCaller(ctx, checks, parsed as never);

        if ("kind" in caller) {
          return mapped({ ok: false, data: null, error: caller });
        }

        const refused = await firstRefusal(
          [options.actions?.guard, actionOptions.guard],
          tenant,
          ctx,
        );

        if (refused) {
          return mapped({ ok: false, data: null, error: refused });
        }

        let settled: Settled;

        try {
          const claim = await actionClaim({
            claims: options.actions?.idempotency,
            name: actionOptions.idempotent,
            key: idempotencyKey,
            auth: ctx.auth,
            tenant,
            args: [parsed, bound],
          });

          settled = await settleOnce(claim, () =>
            recording.settleIn("action", async () =>
              adoptValue(
                options.actions?.from,
                // SAFETY: parsed is the validated input, or the raw input when
                // the action has no schema; requireTenant refused a missing
                // tenant.
                await fn(
                  parsed as never,
                  withExtra(ctx, caller) as never,
                  bound as never,
                ),
              ),
            ),
          );
        } finally {
          // Also when redirect() or notFound() follows a write.
          proxy.flushAfter();
          await writeContextCookies(ctx);
          await logActionStats(
            options.debug?.enabled ? collector : undefined,
            events.logger,
            incomingRequest,
            proxy.statsHeader,
          );
        }

        if (settled.ok) {
          await applyActionEffects(
            actionOptions,
            { tenant, input: parsed, data: settled.data },
            (tags) =>
              invalidate(
                tags,
                actionOptions.refresh === false
                  ? { refresh: false }
                  : undefined,
              ),
          );

          if (actionOptions.evictSession && ctx.auth.kind === "user") {
            await evictSession(ctx.auth.user.id);
          }
        }

        if (settled.ok && mapData) {
          const data = settled.data;
          // SAFETY: the data of a successful run is what `fn` returned, which
          // `mapData` is typed to take.
          settled = await settle(() => mapData(data as never));
        }

        // SAFETY: Out is the Result of the action's return type, which both branches build.
        return mapped(
          (settled.ok
            ? { ok: true, data: settled.data, error: null }
            : { ok: false, data: null, error: settled.error }) as Out,
        );
      };

      // SAFETY: `mapData` changes the data type the declared signature names.
      return run as never;
    },
    blockAction: (client, method, blockOptions, map) =>
      // SAFETY: blockActionOf calls `host.action` with the options and callback it was given.
      blockActionOf(
        actions as never,
        client,
        method,
        blockOptions as never,
        map,
      ),
  };

  return {
    actions,
    base,
    evictSession,
    invalidate,
    proxy,
    recording,
    scope,
    statsFor,
    store,
    userTags,
  };
}

/**
 * `action` and `blockAction` without the proxy, route handlers, records or
 * Server Component reads. Use one factory per bundle: a second instance has its
 * own request memo.
 */
export function createNextActions<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  A extends AnyAuthorizer<V> | undefined = undefined,
  B = unknown,
  V extends AuthzVersionCache = AuthzVersionCache,
  Ex = unknown,
>(
  betterSupabase: BetterSupabase<M, D, F, E, C, P, B>,
  options: Options<A, V, Ex> = {},
): Pick<
  BetterNext<M, F, E, C, P, PermissionRef<A>, B, V, D, Ex>,
  "action" | "blockAction"
> {
  const createStarted = performance.now();
  const { actions } = actionRuntime(betterSupabase, options, false);

  recordCold("create", performance.now() - createStarted);

  // SAFETY: as in createNext, the server builds SupabaseClient<D> from this
  // definition, and finishOutcome adds the app's envelope to each result.
  return actions as Pick<
    BetterNext<M, F, E, C, P, PermissionRef<A>, B, V, D, Ex>,
    "action" | "blockAction"
  >;
}

/**
 * The Next.js adapter: proxy, Server Components, route handlers, server actions
 * and cache tags, on top of `createServer`.
 *
 * ```ts
 * export const bsb = createNext(betterSupabase);
 * ```
 */
export function createNext<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  A extends AnyAuthorizer<V> | undefined = undefined,
  B = unknown,
  V extends AuthzVersionCache = AuthzVersionCache,
  Ex = unknown,
>(
  betterSupabase: BetterSupabase<M, D, F, E, C, P, B>,
  options: Options<A, V, Ex> = {},
): BetterNext<M, F, E, C, P, PermissionRef<A>, B, V, D, Ex> {
  const createStarted = performance.now();

  const {
    actions,
    base,
    evictSession,
    invalidate,
    proxy,
    recording,
    scope: { authorizeCaller, box, current, incoming, incomingAt, tenantFor },
    statsFor,
    store,
    userTags,
  } = actionRuntime(betterSupabase, options, true);

  const { expose } = adapterBase(base, options);
  const { events } = betterSupabase;

  const {
    collector,
    statsHeader,
    statsValue,
    development,
    waitUntil,
    flushAfter,
  } = proxy;

  const { statsForHandle, recordOn, missed } = recording;

  const forget = (userId: string): void => {
    void invalidate(userTags(userId), { refresh: false });
    base.evictSession(userId).catch((cause: unknown) => {
      events.logger.warn("Could not evict the user's session", { cause });
    });
  };

  const getClaimsAt = requestCache(
    (generation: number): Promise<SessionSnapshot<C> | null> =>
      timeFirst("claims", async () =>
        snapshotOf((await incomingAt(generation)).resolution.auth),
      ),
  );

  const getClaims = (): Promise<SessionSnapshot<C> | null> =>
    getClaimsAt(box().generation);

  const context = (
    first?: Request | ScopeOptions,
    contextOptions?: ContextOptions,
  ): Promise<ServerContext<M, F, E, C, P, B>> =>
    first instanceof Request
      ? base.context(first, contextOptions)
      : current(first?.tenant ?? contextOptions?.tenant);

  /** In a support session, the target's view: `impersonator` names the admin. */
  const sessionAt = requestCache(
    async (_generation: number): Promise<AuthSession<C, P>> =>
      toSession(
        options.support
          ? (await current()).auth
          : (await incoming()).resolution.auth,
      ),
  );

  const claims = (): Promise<AuthSession<C, P>> => sessionAt(box().generation);

  const supportCookie = options.support?.options.cookie;
  const supportCookieName = supportCookie?.name ?? SUPPORT_COOKIE;

  const supportCookieOptions = {
    httpOnly: true,
    sameSite: "lax",
    path: supportCookie?.path ?? "/",
    secure: supportCookie?.secure ?? true,
  } as const;

  /**
   * Both read the clock to judge a token's expiry: `resolve` for a cookie
   * session's freshness, `contextFromSession` for a parked snapshot. During a
   * runtime prefetch render the cookies are available, so awaiting them does
   * not keep the read out of the prerender; `io()` suspends there until a real
   * request, so a prerender never judges expiry and never treats an expired
   * session as live. In a request, in a cache scope and outside Next it
   * resolves at once.
   */
  const resolveAtRequest: BetterServer<M, F, E, C, P, B>["resolve"] = async (
    request,
    resolveOptions,
  ) => {
    await io();

    return base.resolve(request, resolveOptions);
  };

  const contextFromSession = async (
    snapshot: SessionSnapshot<C> | null,
    contextOptions?: ContextOptions,
  ): Promise<ServerContext<M, F, E, C, P, B>> => {
    if (snapshot !== null && snapshot.expiresAt !== null) {
      await io();
    }

    return base.contextFromSession(snapshot, contextOptions);
  };

  const withAccounts = withExtra(base, {
    context,
    admin: taintedAdmin(
      adminForRequest(
        (adminContext, adminOptions) => base.admin(adminContext, adminOptions),
        (request) => statsFor(request).stats,
      ),
    ),
    contextFromSession,
    resolve: resolveAtRequest,
    evictSession,
    [ACCOUNT_PARTS]: {
      ...base[ACCOUNT_PARTS],
      // An account change drops the user's cached reads and session memo.
      after: forget,
    },
  });

  const authFlowDeps: AuthFlowDeps<C, P> = {
    env: () => base.env,
    auth: options.auth,
    cookieScopes: options.cookieScopes,
    request: incomingRequest,
    jar: cookies,
    current: getClaims,
    verify: (token) => base.resolve(bearerRequest(token)),
    async publish(resolution, request) {
      await base.sessions.seed(resolution.auth);
      const scope = box();
      scope.committed = { request, resolution };
      scope.generation += 1;
    },
    signedOut: forget,
  };

  /**
   * The context of a cache scope: the request's in `'use cache: private'`, the
   * handed-off snapshot's in `'use cache: remote'`.
   */
  const scopeOf = async (
    cachedOptions: CachedOptions,
  ): Promise<{
    readonly ctx: ServerContext<M, F, E, C, P, B>;
    readonly view: AuthSession<C, P>;
    readonly scope: CacheScope;
    readonly tenant: string | undefined;
  }> => {
    const handle =
      cachedOptions.scope === "remote" ? undefined : cachedOptions.session;

    const handed = handle ? takeHandoff<C>(handle) : undefined;

    if (handle && handed) {
      const ctx = await base.contextFromSession(handed, {
        ...(handle.tenant === null ? {} : { tenant: handle.tenant }),
        ...statsForHandle(handle),
      });

      const view = toSession(ctx.auth);

      return { ctx, view, scope: "private", tenant: tenantFor(ctx, view) };
    }

    if (cachedOptions.scope !== "remote") {
      const [view, ctx] = await Promise.all([
        claims(),
        current(cachedOptions.tenant),
      ]);

      return { ctx, view, scope: "private", tenant: tenantFor(ctx, view) };
    }

    const { key } = cachedOptions;
    const tenant = key.tenant ?? undefined;
    const snapshot = takeHandoff<C>(key);
    noteFill(key);

    const ctx = snapshot
      ? await base.contextFromSession(snapshot, {
          ...(tenant === undefined ? {} : { tenant }),
          ...statsForHandle(key),
        })
      : base.contextFor(
          key.userId === null && key.shared === null && key.support === null
            ? { kind: "none", reason: "none" }
            : {
                kind: "invalid",
                reason: "token",
                error: dbError(
                  "unauthorized",
                  "No caller handed this remote cache key over: call the function through bsb.remote()",
                ),
              },
        );

    return {
      ctx: key.tables
        ? sharedReader(
            ctx,
            key.tables,
            sharedFunctionsOf(betterSupabase.meta, key.functions),
          ).ctx
        : ctx,
      view: toSession(ctx.auth),
      scope: "remote",
      tenant,
    };
  };

  const stageWarn = development
    ? (message: string): void => {
        events.logger.warn(message);
      }
    : undefined;

  const applyEntry = (
    ctx: ServerContext<M, F, E, C, P, B>,
    view: AuthSession<C, P>,
    scope: CacheScope,
    tenant: string | undefined,
    entry: CachedOptions,
  ): void => {
    missed(scope, entry);
    applyCacheEntry({
      ctx,
      view,
      scope,
      tenant,
      entry: withReadSetTables(entry),
      userTags,
      warn: stageWarn,
    });
  };

  /** The bootstrap calls of one request, by session key, schema, rpc and args. */
  const bootstrapCalls = requestCache(
    () => new Map<string, Promise<CurrentUserRow>>(),
  );

  const tenantShare = tenantShareFor({
    meta: betterSupabase.meta,
    hooks: base.authorization,
    authorizer: base.authorizer,
    ...(base.versions ? { versions: base.versions } : {}),
  });

  const warnRefusedShare = shareRefusalLogger(events.logger);

  const durable = durableCacheBinding<ServerContext<M, F, E, C, P, B>, C, P>({
    tenantShare,
    onEntry: (record, handle, value) => {
      recordOn(handle, (recorder) => {
        const bytes = byteSizeOf(value);

        recorder.entry(bytes === undefined ? record : { ...record, bytes });
      });
    },
    events,
    store,
    options: options.durableCache,
    meta: betterSupabase.meta,
    scopeOf: (source, tenant) =>
      scopeOf({
        ...(source ? { session: source } : {}),
        ...(tenant === undefined ? {} : { tenant }),
      }),
    publicScope: () => {
      const ctx = base.contextFor({ kind: "none", reason: "none" }, {});

      return {
        ctx,
        view: toSession(ctx.auth),
        scope: "remote",
        tenant: undefined,
      };
    },
    userTags,
    waitUntil,
  });

  const scoped = scopeMembers(() => next, current, options, base.authorizer);

  const currentUserImpl = async <T, S extends ReadSet = ReadSet>(
    currentUserOptions: CurrentUserOptions<Extract<keyof M, string>, S>,
  ): Promise<CurrentUser<C, P, T, ReadSetResult<S>>> => {
    await awaitStage(currentUserOptions.stage, stageWarn);

    const { ctx, view, scope, tenant } = await scopeOf(currentUserOptions);
    const calls = bootstrapCalls();

    const readMemo = durable.durableMemo(
      { ctx, view, scope, tenant },
      currentUserOptions,
      mapCurrentUserMemo(calls),
    );

    const result = await currentUserWith<C, P, T, S>(
      {
        schema: (call) => currentUserSchema(call, options, betterSupabase),
        evictSession,
        versions: base.versions,
        onEnded: (token, reason) => {
          const status = reason === "user_banned" ? "banned" : "ended";

          markSessionEnded(token, status);
          endTokenSession(token, decodeJwtPayload(token), status);
        },
      },
      ctx,
      currentUserOptions,
      tenant,
      readMemo,
    );

    if (result.session.kind === "user" && !result.sessionActive) {
      return endCurrentUser(result, currentUserOptions);
    }

    if (
      currentUserOptions.require === "user" &&
      result.session.kind !== "user"
    ) {
      return endCurrentUser(result, currentUserOptions, true);
    }

    const recorded =
      betterSupabase.meta.bootstrap?.tables?.[currentUserOptions.rpc] ?? [];

    applyEntry(ctx, view, scope, result.tenant ?? undefined, {
      ...currentUserOptions,
      tables: [...new Set([...(currentUserOptions.tables ?? []), ...recorded])],
    });

    return result;
  };

  const plainRoute = plainRouteOf<
    ServerContext<M, F, E, C, P, B>,
    RouteOptions<C, P, boolean, PermissionRef<A>, never> & {
      readonly status?: number;
    }
  >({
    handle: (request, run, routeOptions) =>
      handle(base, request, run, {
        ...routeOptions,
        expose,
        context: statsFor(request),
        waitUntil,
      }),
    authorize: (ctx, routeOptions, request) =>
      authorizeCaller(ctx, routeOptions, request),
    statsHeader: collector
      ? { name: statsHeader, value: statsValue }
      : undefined,
  });

  const next: BetterNext<M, F, E, C, P, PermissionRef<A>, B, V> = extendServer<
    BetterNext<M, F, E, C, P, PermissionRef<A>, B, V>
  >(withAccounts, {
    claims,
    getClaims,
    refreshSessionCache: async () =>
      refreshCallerCache(await getClaims(), base),

    async cached(cachedOptions = {}) {
      await awaitStage(cachedOptions.stage, stageWarn);

      const resolved = await scopeOf(cachedOptions);
      const { ctx, view, scope, tenant } = resolved;
      applyEntry(ctx, view, scope, tenant, cachedOptions);

      const db = durable.durableDb(resolved, ctx.db, cachedOptions);

      return withExtra(ctx, { session: view, db });
    },

    // `contextFor` takes the auth state it is given and never reads cookies or
    // headers, so this runs inside a plain "use cache" scope, and the anon
    // client carries no caller identity (tests/next/public.test.ts).
    public(publicOptions = {}) {
      const { tenant } = publicOptions;

      const ctx = base.contextFor(
        { kind: "none", reason: "none" },
        tenant === undefined ? {} : { tenant },
      );

      const view = toSession(ctx.auth);
      applyEntry(ctx, view, "remote", tenant, publicOptions);

      return Promise.resolve(withExtra(ctx, { session: view }));
    },

    async user() {
      const { ctx, view, scope, tenant } = await scopeOf({});
      applyEntry(ctx, view, scope, tenant, { life: { stale: 300 } });

      return gateUserOf(view, tenant);
    },

    async sessionHandle(handleOptions = {}) {
      const ctx = await current(handleOptions.tenant);
      const view = toSession(ctx.auth);
      // A support session's restrictions live in its context, which a scope
      // can't rebuild from a handle: it reads the request's own.
      const snapshot = ctx.support ? null : snapshotOf(ctx.auth);

      const handle = await cacheKeyOf({
        userId: view.kind === "user" ? view.user.id : null,
        tenant: tenantFor(ctx, view),
        support: ctx.support?.session.id ?? null,
        snapshot,
        share: "session",
        meta: betterSupabase.meta,
      });

      parkUntilResponseEnds(
        handle,
        snapshot,
        snapshot ? await recording.currentId() : undefined,
      );

      return handle;
    },

    remote(fn, remoteOptions = {}) {
      return async (...args) => {
        const ctx = await current(remoteOptions.tenant?.(...args));
        const view = toSession(ctx.auth);
        // A support session's restrictions live in its context, which a remote
        // scope can't rebuild: its calls get no token.
        const snapshot = ctx.support ? null : snapshotOf(ctx.auth);

        const key = await remoteKeyOf({
          ctx,
          view,
          snapshot,
          tenant: tenantFor(ctx, view),
          options: remoteOptions,
          meta: betterSupabase.meta,
          tenantShare,
          onRefused: (error) => {
            warnRefusedShare("bsb.remote()", error);
          },
        });

        const requestId = collector
          ? requestIdOf((await incoming()).request.headers)
          : undefined;

        const release = handOff(key, snapshot, requestId);

        const id = remoteOptions.name ?? fn.name;
        const done = recording.remoteCall(key, id, requestId);

        try {
          const value = await fn(key, ...args);
          done();

          return value;
        } finally {
          release();
        }
      };
    },

    durableCached: durable.durableCached,

    async expireTags(tags, expireOptions = {}) {
      const profile =
        expireOptions.revalidate ??
        (expireOptions.refresh === false ? { expire: 1 } : undefined);

      invalidateAll(
        tags,
        profile,
        expireOptions.refresh === undefined
          ? {}
          : { refresh: expireOptions.refresh },
      );
      await store.expireTagsNow(tags);
    },

    statsFetch: recording.statsFetch,

    phase: recording.inPhase,

    // SAFETY: under `require: "user"` with `redirect`, a caller without an
    // active user session redirects before `currentUserImpl` returns.
    currentUser: currentUserImpl as BetterNext<
      M,
      F,
      E,
      C,
      P,
      PermissionRef<A>,
      B,
      V
    >["currentUser"],

    async getAccess(source, accessOptions = {}) {
      const boot = source && "session" in source ? source : undefined;
      const tenant = boot?.tenant ?? undefined;

      const snapshot = isSessionSnapshot(source)
        ? source
        : accessOptions.key
          ? (takeHandoff<C>(accessOptions.key) ?? null)
          : await getClaims();

      const ctx = await base.contextFromSession(snapshot, {
        ...(tenant === undefined ? {} : { tenant }),
        ...(accessOptions.key ? statsForHandle(accessOptions.key) : {}),
      });

      return accessOf<ServerContext<M, F, E, C, P, B>, C, P, PermissionRef<A>>(
        ctx,
        {
          tenant: tenant ?? tenantFor(ctx, toSession(ctx.auth)) ?? null,
          authzVersion: boot
            ? boot.authzVersion
            : (snapshot?.authzVersion ?? null),
          authorizer: base.authorizer,
        },
      );
    },

    locale: () => rootParam(options.rootParams?.locale),
    brand: () => rootParam(options.rootParams?.brand),
    ...scoped,
    heldPermissions: options.heldPermissions,

    async liveCount(spec, db) {
      const runner = db ?? (await current()).db;
      const result = await runner.$run(spec);

      return {
        spec,
        count:
          result.ok && typeof result.data === "number" ? result.data : null,
        at: Date.now(),
      };
    },

    proxy: proxyHandler<C, P>({ ...proxy, base, logger: events.logger }),

    // SAFETY: the two overloads of `route`, told apart by the first argument.
    route: routeOverloads(plainRoute, rethrowNextControlFlow) as never,

    [RESOURCES_HOST]: {
      instance: betterSupabase,
      authorizer: base.authorizer,
      expose,
      serve: (request, run, serveOptions) =>
        handle(base, request, (ctx) => run(ctx.db), {
          ...serveOptions,
          expose,
          context: statsFor(request),
          waitUntil,
          rethrow: rethrowNextControlFlow,
        }),
    },

    waitUntil,

    debugRoute: () => debugRoute(collector, statsHeader, statsValue),

    ...actions,

    require: async (requireOptions = {}) => {
      const ctx = await current(requireOptions.tenant);

      const caller = await requireCaller(
        ctx.auth,
        requireOptions,
        tenantFor(ctx, toSession(ctx.auth)),
        base.authorizer,
        ctx,
      );

      if ("kind" in caller) {
        interrupt(caller);
      }

      // SAFETY: requireTenant refused a missing tenant.
      return withExtra(ctx, caller) as never;
    },

    async startSupport(request) {
      const { resolution } = await incoming();
      const started = await base.support.start(resolution.auth, request);
      flushAfter();

      if (!started.ok) {
        return { ok: false, data: null, error: started.error };
      }

      const { session: support } = started.data;
      (await cookies()).set(supportCookieName, support.id, {
        ...supportCookieOptions,
        maxAge: supportCookieMaxAge(support),
      });

      if (resolution.auth.kind === "user") {
        await invalidate(userTags(resolution.auth.user.id));
      }

      return {
        ok: true,
        data: {
          sessionId: support.id,
          targetUserId: support.targetUserId,
          readOnly: support.readOnly,
          expiresAt: support.expiresAt.toString(),
        },
        error: null,
      };
    },

    async stopSupport() {
      const { request, resolution } = await incoming();
      const jar = await cookies();
      const id = base.support.sessionIdOf(request);
      jar.delete({ name: supportCookieName, path: supportCookieOptions.path });

      if (!id) {
        return { ok: true, data: { ended: false }, error: null };
      }

      const stopped = await base.support.stop(resolution.auth, id);
      flushAfter();
      await invalidate([
        supportTag(id),
        ...(resolution.auth.kind === "user"
          ? userTags(resolution.auth.user.id)
          : []),
      ]);

      return stopped.ok
        ? { ok: true, data: { ended: stopped.data.ended }, error: null }
        : { ok: false, data: null, error: stopped.error };
    },

    [AUTH_FLOWS_HOST]: authFlowDeps,

    tag(table, id, tagOptions = {}) {
      applyCacheTags([
        ...tableTags(table, tagOptions),
        ...(id === undefined ? [] : recordTags(table, id, tagOptions)),
      ]);
    },

    tags(target, tagOptions = {}) {
      const entries = isReadSet(target)
        ? Object.values(target.specs)
        : isList(target)
          ? target
          : [target];

      const tags = new Set<string>();

      for (const table of isReadSet(target) ? readSetTables(target) : []) {
        for (const tag of tableTags(table, tagOptions)) {
          tags.add(tag);
        }
      }

      for (const spec of entries) {
        if (isFunctionSpec(spec)) {
          for (const table of spec.tables ?? []) {
            for (const tag of tableTags(table, tagOptions)) {
              tags.add(tag);
            }
          }

          continue;
        }

        if (!isQuerySpec(spec)) {
          continue;
        }

        for (const table of betterSupabase.tablesOf(spec)) {
          for (const tag of tableTags(table, tagOptions)) {
            tags.add(tag);
          }
        }

        const [id] = spec.args;

        if (
          spec.method === "get" &&
          (typeof id === "string" || typeof id === "number")
        ) {
          for (const tag of recordTags(spec.table, id, tagOptions)) {
            tags.add(tag);
          }
        }
      }

      applyCacheTags(tags);
    },

    withContext: (factory) =>
      withContextFactory(next, factory, (ctx) => toSession(ctx.auth)),

    record: (type) => recordServer(next, type),

    recordAt: (type, id) => recordAtServer(next, type, id),
  });

  recordCold("create", performance.now() - createStarted);

  // SAFETY: the contexts differ only in `supabase`, which the server builds as SupabaseClient<D>
  // from the same BetterSupabase<…, D>; its untyped default is the same client.
  return next as BetterNext<M, F, E, C, P, PermissionRef<A>, B, V, D, Ex>;
}
