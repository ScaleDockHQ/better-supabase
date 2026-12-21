import { workUnitAsyncStorage } from "next/dist/server/app-render/work-unit-async-storage.external.js";

import type { AuthState } from "../auth/resolve.ts";
import type { AuthSession } from "../auth/view.ts";
import type { CacheAdapter } from "../core/cache.ts";
import type { DurableCache, DurableCacheStore } from "../core/durable-cache.ts";
import type { EventHub } from "../core/events.ts";
import type {
  ExecuteContext,
  ExecuteResult,
  Executor,
  RpcContext,
} from "../core/executor.ts";
import type { Result } from "../core/result.ts";
import type { CacheEntryStat } from "../core/stats.ts";
import type { Operation } from "../ir/types.ts";
import type { SchemaMeta } from "../schema/types.ts";
import type {
  CurrentUserMemo,
  CurrentUserRow,
} from "../server/current-user.ts";
import type { TenantShare } from "../server/tenant-share.ts";
import type {
  CacheScope,
  CachedOptions,
  DurableReadsOptions,
  DurableCachedFunction,
  DurableCachedOptions,
  DurableCachedServed,
  NextDurableCacheOptions,
  SessionHandle,
} from "./types.ts";

import { snapshotOf } from "../auth/snapshot.ts";
import { canonicalJson } from "../core/canonical-json.ts";
import {
  createDurableCache,
  durableCacheKey,
  durableCacheVersionOf,
  memoryDurableCacheStore,
} from "../core/durable-cache.ts";
import { rpcFunction } from "../core/rpc-result.ts";
import { cacheTagsOf } from "../core/tags.ts";
import {
  sharedFunctionsOf,
  sharedReader,
  tablesWithFunctions,
} from "../server/tenant-share.ts";
import { withReadSetTables } from "./action-bound.ts";
import { tableTags } from "./cache.ts";
import { applyCacheEntry } from "./entry.ts";
import { cacheKeyOf } from "./session-handle.ts";

const DEFAULT_REVALIDATE = 300;
const DEFAULT_EXPIRE = 86_400;

/**
 * Whether the current work unit is a Next.js cache scope that accepts
 * `cacheLife()`.
 */
function inCacheScope(): boolean {
  const type = workUnitAsyncStorage.getStore()?.type;

  return (
    type === "cache" || type === "private-cache" || type === "unstable-cache"
  );
}

/**
 * A function call that must not be stored. Thrown from the fill so the kept
 * store never writes the envelope, then caught and returned as the result.
 */
class UncachedRpc extends Error {
  readonly result: Result<unknown>;

  constructor(result: Result<unknown>) {
    super("durable cache rpc");
    this.name = "UncachedRpc";
    this.result = result;
  }
}

function schemaOf(value: unknown): SchemaMeta | undefined {
  if (
    typeof value === "object" &&
    value !== null &&
    "functions" in value &&
    "tables" in value
  ) {
    // SAFETY: createNext passes the definition's SchemaMeta as deps.meta.
    return value as SchemaMeta;
  }

  return undefined;
}

/**
 * A function call is kept when the caller named the tables it reads, unless the
 * schema says the function is volatile. A function the schema doesn't name (a
 * block call, an API function) is kept: the tables are the expiry.
 */
function keepsRpc(
  context: RpcContext,
  tables: readonly string[] | undefined,
  meta: SchemaMeta | undefined,
  name: string,
  args: Readonly<Record<string, unknown>>,
): boolean {
  if (tables === undefined || tables.length === 0) {
    return false;
  }

  const fn =
    context.function ??
    (meta === undefined
      ? undefined
      : rpcFunction(meta, name, context.schema, args));

  if (fn?.volatility === "volatile") {
    return false;
  }

  if (
    context.get === true ||
    fn?.volatility === "stable" ||
    fn?.volatility === "immutable"
  ) {
    return true;
  }

  // The schema doesn't name it. The caller listed the tables it reads.
  return fn === undefined;
}

interface DurableCacheScope<Ctx, C, P> {
  readonly ctx: Ctx;
  readonly view: AuthSession<C, P>;
  readonly scope: CacheScope;
  readonly tenant: string | undefined;
}

type DurableCacheContext<C, P> = {
  readonly auth: AuthState<C, P>;
  readonly support?: { readonly session: { readonly id: string } } | null;
};

interface StoreHost {
  readonly events: EventHub;
  cache(adapter: CacheAdapter): () => void;
}

/** What `bsb.durableCached()` needs from `createNext`. */
export interface DurableCacheDeps<Ctx extends DurableCacheContext<C, P>, C, P> {
  readonly events: EventHub;
  readonly options: NextDurableCacheOptions | undefined;
  readonly store: DurableStore;
  readonly meta: unknown;
  readonly scopeOf: (
    source: SessionHandle | undefined,
    tenant: string | undefined,
  ) => Promise<DurableCacheScope<Ctx, C, P>>;
  readonly userTags: (userId: string) => readonly string[];
  readonly waitUntil: (work: Promise<unknown>) => void;
  /** Records how a call was served, on the request `source` came from. */
  readonly onEntry?: (
    record: CacheEntryStat,
    source: SessionHandle | undefined,
    /** What the call returned, for its size. */
    value: unknown,
  ) => void;
  /** The `anon` context a `share: "public"` entry fills with. */
  readonly publicScope: () => DurableCacheScope<Ctx, C, P>;
  /** How a `share: "tenant"` entry of `ctx` that reads `tables` is keyed. */
  readonly tenantShare: (
    ctx: Ctx,
    tables: readonly string[],
    tenant: string | undefined,
    functions?: readonly string[],
  ) => Promise<TenantShare>;
}

export interface DurableCacheBinding<Ctx, C = unknown, P = unknown> {
  readonly durableCached: <A extends readonly unknown[], R>(
    fn: (ctx: Ctx, ...args: A) => Promise<R>,
    options: DurableCachedOptions<string, A>,
  ) => DurableCachedFunction<A, R>;
  /**
   * The wrapper `bsb.cached({ durableReads })` puts around a client's executor:
   * its reads go through the durable cache store, keyed on the user and the
   * operation.
   */
  readonly durableReads: (
    scope: DurableCacheScope<Ctx, C, P>,
    keep: DurableReadsOptions,
  ) => (executor: Executor) => Executor;
  /**
   * `memo` with each answer kept for `bootstrap({ durable })`; `memo` itself
   * for a call without it, a support session or a token that failed to verify.
   */
  readonly durableMemo: (
    scope: DurableCacheScope<Ctx, C, P>,
    call: {
      readonly rpc: string;
      readonly durable?: CurrentUserDurableOptions | undefined;
      readonly tables?: readonly string[] | undefined;
    },
    memo: CurrentUserMemo,
  ) => CurrentUserMemo;
  /** `ctx.db` of a `bsb.cached({ durableReads })` scope, with its reads kept. */
  readonly durableDb: <
    Db extends { $wrapExecutor: (wrap: (e: Executor) => Executor) => Db },
  >(
    scope: DurableCacheScope<Ctx, C, P>,
    db: Db,
    options: CachedOptions,
  ) => Db;
}

interface DurableStore {
  readonly current: () => DurableCacheStore | undefined;
  readonly attach: (store: DurableCacheStore) => void;
  /**
   * Expires `tags` in the durable cache store, as `invalidateAll` does for
   * Next.js. A store the app named is opened for it; the default memory store
   * only when a kept function already ran. Failures are logged.
   */
  readonly expireTags: (tags: readonly string[]) => Promise<void>;
  /** The same, resolving once the store has expired them; rejects on failure. */
  readonly expireTagsNow: (tags: readonly string[]) => Promise<void>;
}

/** `CurrentUserOptions.durable`. */
type CurrentUserDurableOptions =
  | true
  | { readonly life?: { readonly revalidate?: number } };

/** The memory store of an app that names none, one per `betterSupabase`. */
const defaultStores = new WeakMap<EventHub, DurableCacheStore>();

/** Every definition that writes to a store needs its own mutation listener. */
const attached = new WeakMap<DurableCacheStore, WeakSet<EventHub>>();

/** The durable cache of each store, so two `createNext` calls share one. */
const caches = new WeakMap<DurableCacheStore, DurableCache>();

/**
 * A writer needs only the store's `expireTags`, never the reader or its memory
 * fallback.
 */
export function durableStore(
  host: StoreHost,
  options: NextDurableCacheOptions | undefined,
  onTagCalls: (calls: number, tags: readonly string[]) => void,
): DurableStore {
  const { events } = host;
  const current = () => options?.store ?? defaultStores.get(events);

  const expire = async (
    store: DurableCacheStore,
    tags: readonly string[],
  ): Promise<void> => {
    if (tags.length > 0) {
      await store.expireTags(tags);
      // The store expires a batch of 16 tags per call.
      onTagCalls(Math.ceil(tags.length / 16), tags);
    }
  };

  const attach = (store: DurableCacheStore): void => {
    const hubs = attached.get(store) ?? new WeakSet<EventHub>();

    if (!hubs.has(events)) {
      hubs.add(events);
      attached.set(store, hubs);
      defaultStores.set(events, defaultStores.get(events) ?? store);
      host.cache({
        name: "durable",
        invalidate: (target) => expire(store, cacheTagsOf(target)),
      });
    }
  };

  const expireTagsNow = async (tags: readonly string[]): Promise<void> => {
    const store = current();

    if (store) {
      attach(store);
      await expire(store, tags);
    }
  };

  const expireTags = (tags: readonly string[]): Promise<void> =>
    expireTagsNow(tags).catch((cause: unknown) => {
      events.logger.warn("bsb.durableCached() could not expire its tags", {
        cause,
      });
    });

  return { current, attach, expireTags, expireTagsNow };
}

/** `bsb.durableCached()`, bound to one `createNext`. */
export function durableCacheBinding<
  Ctx extends DurableCacheContext<C, P>,
  C,
  P,
>(deps: DurableCacheDeps<Ctx, C, P>): DurableCacheBinding<Ctx, C, P> {
  let cache: DurableCache | undefined;
  let version: Promise<string> | undefined;
  // SAFETY: `createNext` passes the generated schema's meta, or nothing.
  const schemaMeta = deps.meta as SchemaMeta | undefined;
  /** Functions whose `share: "tenant"` refusal was logged. */
  const warned = new Set<string>();

  const cacheOf = (): DurableCache => {
    if (!cache) {
      const store = deps.store.current() ?? memoryDurableCacheStore();
      deps.store.attach(store);

      cache =
        caches.get(store) ??
        createDurableCache({
          store,
          onSkip: deps.options?.onSkip,
          wait: deps.options?.wait,
          onError: (cause) => {
            deps.events.logger.warn(
              "bsb.durableCached() could not reach its store",
              { cause },
            );
          },
        });
      caches.set(store, cache);
    }

    return cache;
  };

  const schemaVersion = (): Promise<string> => {
    version ??= durableCacheVersionOf(deps.meta).catch(() => "0");

    return version;
  };

  const build = <A extends readonly unknown[], R>(
    fn: (ctx: Ctx, ...args: A) => Promise<R>,
    options: DurableCachedOptions<string, A>,
  ): DurableCachedFunction<A, R> & {
    in(resolved: DurableCacheScope<Ctx, C, P>, ...args: A): Promise<R>;
    servedIn(
      resolved: DurableCacheScope<Ctx, C, P>,
      ...args: A
    ): Promise<DurableCachedServed<R>>;
  } => {
    const revalidate = options.life?.revalidate ?? DEFAULT_REVALIDATE;
    const expire = Math.max(options.life?.expire ?? DEFAULT_EXPIRE, revalidate);

    const run = async (
      source: SessionHandle | undefined,
      args: A,
      resolved?: DurableCacheScope<Ctx, C, P>,
    ): Promise<DurableCachedServed<R>> => {
      const open = options.share === "public";

      // A public entry never reads the request, so it runs in a plain
      // "use cache" scope too.
      const { ctx, view, scope, tenant } =
        resolved ??
        (open
          ? deps.publicScope()
          : await deps.scopeOf(source, options.tenant?.(...args)));

      const appTags =
        typeof options.tags === "function"
          ? options.tags(...args)
          : (options.tags ?? []);

      const declared = tablesWithFunctions(
        schemaMeta,
        options.tables ?? [],
        options.functions,
      );

      const entry = withReadSetTables({
        ...(declared.length > 0 ? { tables: declared } : {}),
        ...(options.readSet ? { readSet: options.readSet } : {}),
        tags: appTags,
        life: { stale: revalidate, revalidate, expire },
      });

      if (inCacheScope()) {
        try {
          applyCacheEntry({
            ctx,
            view,
            scope,
            tenant,
            entry,
            userTags: deps.userTags,
            warn: undefined,
          });
        } catch {
          // A cache wrapper that does not accept cacheLife still serves from
          // the durable store.
        }
      }

      // A support session reads with restrictions a shared entry can't carry,
      // and a failed auth must reach the function to report it.
      if (ctx.support || ctx.auth.kind === "invalid") {
        return { value: await fn(ctx, ...args), stale: false };
      }

      const tables = entry.tables ?? [];

      const decided: TenantShare =
        options.share === "tenant"
          ? await deps.tenantShare(ctx, tables, tenant, options.functions)
          : { kind: "user" };

      const shared = open
        ? "public"
        : decided.kind === "shared"
          ? decided.key
          : undefined;

      const share = canonicalJson(
        await cacheKeyOf({
          userId: view.kind === "user" ? view.user.id : null,
          tenant,
          support: null,
          snapshot: snapshotOf(ctx.auth),
          // `version` carries the schema hash.
          meta: undefined,
          share:
            shared === undefined
              ? "user"
              : { key: () => (open ? "public" : `tenant:${shared}`) },
        }),
      );

      const key = await durableCacheKey({
        name: options.name,
        args,
        share,
        version: options.version ?? (await schemaVersion()),
      });

      if (decided.kind === "refused") {
        if (!warned.has(options.name)) {
          warned.add(options.name);
          deps.events.logger.warn(
            `bsb.durableCached("${options.name}") keeps its entries per user: ${decided.error.message}`,
            { error: decided.error },
          );
        }

        deps.options?.onSkip?.({
          name: options.name,
          key,
          reason: "share",
          detail: decided.error.message,
        });
      }

      const reader =
        shared === undefined
          ? undefined
          : sharedReader(
              ctx,
              tables,
              sharedFunctionsOf(schemaMeta, options.functions),
            );

      const tags = [
        ...(view.kind === "user" && shared === undefined
          ? deps.userTags(view.user.id)
          : []),
        ...appTags,
        ...tables.flatMap((table) =>
          tableTags(table, tenant === undefined ? {} : { tenant }),
        ),
      ];

      const served = await cacheOf().serve({
        name: options.name,
        key,
        tags,
        revalidate,
        expire,
        fill: () => fn(reader?.ctx ?? ctx, ...args),
        refuse: reader ? () => reader.guard.refused()?.message : undefined,
        background: deps.waitUntil,
      });

      deps.onEntry?.(
        {
          id: options.name,
          kind: "durable",
          outcome: served.outcome,
          ...(served.fillMs === undefined ? {} : { fillMs: served.fillMs }),
        },
        source,
        served.value,
      );

      return { value: served.value, stale: served.outcome === "stale" };
    };

    const valueOf = async (
      pending: Promise<DurableCachedServed<R>>,
    ): Promise<R> => (await pending).value;

    return Object.assign((...args: A) => valueOf(run(undefined, args)), {
      as:
        (source: SessionHandle) =>
        (...args: A) =>
          valueOf(run(source, args)),
      served: (...args: A) => run(undefined, args),
      in: (resolved: DurableCacheScope<Ctx, C, P>, ...args: A) =>
        valueOf(run(undefined, args, resolved)),
      servedIn: (resolved: DurableCacheScope<Ctx, C, P>, ...args: A) =>
        run(undefined, args, resolved),
    });
  };

  const durableCached = <A extends readonly unknown[], R>(
    fn: (ctx: Ctx, ...args: A) => Promise<R>,
    options: DurableCachedOptions<string, A>,
  ): DurableCachedFunction<A, R> => build(fn, options);

  const durableReads =
    (
      scope: DurableCacheScope<Ctx, C, P>,
      keep: DurableReadsOptions,
    ): ((executor: Executor) => Executor) =>
    (inner) => {
      const read = (
        op: Operation,
        context: ExecuteContext,
      ): Promise<Result<ExecuteResult>> => {
        // A function source, or an operation JSON can't carry, is not kept.
        let canonical: string;

        if (op.kind !== "select" || op.source !== undefined) {
          return inner.execute(op, context);
        }

        try {
          canonical = canonicalJson({ ...op, table: op.table.key });
        } catch {
          return inner.execute(op, context);
        }

        const table = op.table.key;

        const fn = build(
          (_ctx: Ctx, _operation: string) => inner.execute(op, context),
          {
            name: `${keep.name}:${table}`,
            tables: [table],
            ...(keep.life ? { life: keep.life } : {}),
            ...(keep.version === undefined ? {} : { version: keep.version }),
          },
        );

        return fn.in(scope, canonical);
      };

      const call = inner.rpc?.bind(inner);
      const meta = schemaOf(deps.meta);

      if (call === undefined) {
        return { ...inner, execute: read };
      }

      const rpc = (
        name: string,
        args: Readonly<Record<string, unknown>>,
        context: RpcContext,
      ): Promise<Result<unknown>> => {
        const tables = keep.tables;

        if (
          tables === undefined ||
          !keepsRpc(context, tables, meta, name, args)
        ) {
          return call(name, args, context);
        }

        let canonical: string;

        try {
          canonical = canonicalJson({ schema: context.schema, name, args });
        } catch {
          return call(name, args, context);
        }

        const fn = build(
          async (_ctx: Ctx, _key: string) => {
            const result = await call(name, args, context);

            if (!result.ok) {
              throw new UncachedRpc(result);
            }

            return result;
          },
          {
            name: `${keep.name}:rpc:${context.schema}.${name}`,
            tables,
            ...(keep.life ? { life: keep.life } : {}),
            ...(keep.version === undefined ? {} : { version: keep.version }),
          },
        );

        return fn.in(scope, canonical).catch((error: unknown) => {
          if (error instanceof UncachedRpc) {
            return error.result;
          }

          throw error;
        });
      };

      return { ...inner, execute: read, rpc };
    };

  const durableMemo = (
    scope: DurableCacheScope<Ctx, C, P>,
    call: {
      readonly rpc: string;
      readonly durable?: CurrentUserDurableOptions | undefined;
      readonly tables?: readonly string[] | undefined;
    },
    memo: CurrentUserMemo,
  ): CurrentUserMemo => {
    const keep = call.durable;

    if (!keep || scope.ctx.support || scope.ctx.auth.kind === "invalid") {
      return memo;
    }

    const revalidate =
      (keep === true ? undefined : keep.life?.revalidate) ?? 30;

    return Object.assign(
      (key: string, run: () => Promise<CurrentUserRow>) =>
        memo(key, async () => {
          const served = await build((_ctx: Ctx, _key: string) => run(), {
            name: `current-user:${call.rpc}`,
            tables: [
              ...new Set([
                ...(call.tables ?? []),
                ...(schemaMeta?.bootstrap?.tables?.[call.rpc] ?? []),
              ]),
            ],
            life: { revalidate },
          }).servedIn(scope, key);

          return served.stale
            ? { ...served.value, cacheStale: true }
            : served.value;
        }),
      memo.has ? { has: memo.has } : {},
    );
  };

  const durableDb = <
    Db extends { $wrapExecutor: (wrap: (e: Executor) => Executor) => Db },
  >(
    scope: DurableCacheScope<Ctx, C, P>,
    db: Db,
    options: CachedOptions,
  ): Db => {
    const keep = "durableReads" in options ? options.durableReads : undefined;

    return !keep || scope.ctx.support || scope.ctx.auth.kind === "invalid"
      ? db
      : db.$wrapExecutor(durableReads(scope, keep));
  };

  return { durableCached, durableReads, durableDb, durableMemo };
}
