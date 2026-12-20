import type { SessionSnapshot } from "../auth/snapshot.ts";
import type {
  DurableCacheSkip,
  DurableCacheStore,
} from "../core/durable-cache.ts";
import type { ReadSet } from "../core/read-set.ts";
import type { CurrentUserCallOptions } from "../server/current-user.ts";
import type { ScopeOptions } from "./types-routes.ts";

export interface NextDurableCacheOptions {
  /**
   * `vercelRuntimeCacheAdapter(getCache)`, `postgresDurableCacheStore(...)` or
   * your own. Defaults to `memoryDurableCacheStore()`, which each instance has
   * on its own.
   */
  readonly store?: DurableCacheStore;
  /** Called for each fill that was not stored, such as one over 2 MB. */
  readonly onSkip?: (skip: DurableCacheSkip) => void;
  /**
   * Milliseconds a miss waits for the fill another instance holds the lease
   * for, before it fills itself. Only stores with `lease` coordinate instances.
   * Default: 250.
   */
  readonly wait?: number;
}

/**
 * Where a `bsb.cached()` entry lives: `"use cache: private"` or `"use cache:
 * remote"`.
 */
export type CacheScope = "private" | "remote";

/**
 * The render stage a `bsb.cached()` or `bsb.currentUser()` read waits for:
 * `"prefetch"` awaits `prefetch()` and `"navigation"` awaits `navigation()`
 * from `next/cache`, so the read leaves the App Shell and, for `"navigation"`,
 * per-link prefetches too. A `<Link prefetch="navigation">` (Next.js 16.5)
 * still renders a `"navigation"` read before the click.
 */
export type CachedStage = "prefetch" | "navigation";

/** `cacheLife` for a `bsb.cached()` or `bsb.currentUser()` entry. */
export interface CachedLife {
  /**
   * Seconds the client router reuses the entry. Defaults to 300, the shortest
   * time that keeps a private entry in the App Shell; the token's lifetime
   * doesn't cap it, since the proxy refreshes prefetches and sign-out evicts
   * the session tags. Below 300 the entry leaves the App Shell, below 30 the
   * prerender (development warns about both).
   */
  readonly stale?: number;
  /**
   * Defaults to 300 in the remote scope, and to the profile's in the private
   * one.
   */
  readonly revalidate?: number;
  /**
   * Defaults to 3600 in the remote scope, and to the profile's in the private
   * one.
   */
  readonly expire?: number;
  /**
   * Caps `stale` at the seconds left on the access token, and 0 once fewer than
   * 30 are left: the behavior before 0.35.
   */
  readonly capToToken?: boolean;
}

/**
 * Who shares a remote entry. `"session"` keys it on the Auth session, `"user"`
 * on the user across sessions. `{ key }` keys it on what the function returns
 * for the caller, such as a tenant and role fingerprint: that is the app's own
 * authorization decision, since every caller with the same key reads the
 * entry.
 */
export type CacheShare<C = unknown> =
  | "session"
  | "user"
  | { readonly key: (snapshot: SessionSnapshot<C> | null) => string };

/**
 * The serializable key parts `bsb.remote()` passes to a `"use cache: remote"`
 * function. They never hold the token; the function gets it through
 * `bsb.cached({ scope: "remote", key })`, from a handoff only the verified
 * caller's request filled.
 */
export interface RemoteCacheKey {
  readonly userId: string | null;
  readonly sessionId: string | null;
  readonly tenant: string | null;
  readonly authzVersion: number | null;
  /** The `{ key }` share's value. */
  readonly shared: string | null;
  /** The support session the caller acts in. */
  readonly support: string | null;
  /**
   * A hash of the generated schema meta, so an entry filled before a migration
   * and `gen` is not read after it, also when
   * `experimental.durableUseCacheEntries` keeps entries across deploys. `null`
   * without a generated schema.
   */
  readonly schema: string | null;
  /** The better-supabase version that filled the entry. */
  readonly library: string;
  /** The tables a `share: "tenant"` entry may read. */
  readonly tables?: readonly string[];
  /** The functions a `share: "tenant"` entry may call. */
  readonly functions?: readonly string[];
}

/** The serializable handle of a parked session; see `bsb.sessionHandle()`. */
export type SessionHandle = RemoteCacheKey;

export interface RemoteOptions<
  C = unknown,
  A extends readonly unknown[] = readonly unknown[],
> {
  /**
   * Defaults to `"session"`. `"tenant"` keys the entry on the tenant and the
   * grant the authorization provider's `shareKey` hook names, when every table
   * in `tables` is one the provider's `tables` shares per tenant, and the
   * remote scope's context then reads only `tables`, through the first caller's
   * own client under RLS. Otherwise it falls back to `"user"`.
   */
  readonly share?: CacheShare<C> | "tenant";
  /** The tables a `share: "tenant"` function reads. */
  readonly tables?: readonly string[];
  /** The functions it calls, as for `bsb.durableCached()`. */
  readonly functions?: readonly string[];
  /**
   * The active tenant from the function's arguments, as for `bsb.context({
   * tenant })`.
   */
  readonly tenant?: (...args: A) => string | undefined;
  /**
   * Names the function's entry records in request stats. Defaults to the
   * function's name, which a bundler may rename, then `"remote"`.
   */
  readonly name?: string;
}

export interface DurableCachedOptions<
  T extends string = string,
  A extends readonly unknown[] = readonly unknown[],
> {
  /**
   * Names the function in the key and in reports. Required: a bundler may
   * rename the function, and two functions with one name share entries.
   */
  readonly name: string;
  /** Tables the function reads: a write to one expires the entry. */
  readonly tables?: readonly T[];
  /** A read set the function reads: its tables are added to `tables`. */
  readonly readSet?: ReadSet;
  /** More tags, or a function of the arguments that returns them. */
  readonly tags?: readonly string[] | ((...args: A) => readonly string[]);
  /**
   * Seconds the entry is fresh (`revalidate`, default 300) and kept, stale,
   * until a call refreshes it (`expire`, default 86400).
   */
  readonly life?: { readonly revalidate?: number; readonly expire?: number };
  /**
   * Part of the key. Change it when the function's result changes shape.
   * Defaults to a hash of the generated schema, so a migration starts new
   * entries; the build id is never part of the key.
   */
  readonly version?: string;
  /** The active tenant from the arguments, as for `bsb.remote()`. */
  readonly tenant?: (...args: A) => string | undefined;
  /**
   * Who shares an entry. `"user"` (the default) keys it on the user. `"tenant"`
   * keys it on the tenant and the grant the authorization provider's `shareKey`
   * hook names, when every table in `tables` is one the provider's `tables`
   * shares per tenant; the fill then reads only those tables, through the
   * caller's own client under RLS. Without the hook, a tenant or a sharable
   * table, the entry stays per user. `"public"` keeps one entry for every
   * visitor and fills it as the `anon` role, under RLS, without reading the
   * request: for data with no tenant, such as plans or currencies. The fill
   * reads only `tables`, and `tenant` is ignored.
   */
  readonly share?: "user" | "tenant" | "public";
  /**
   * Functions the function calls with `$rpc`, by database name. Each needs an
   * entry in the authorization provider's `sharedFunctions`: the tables it
   * reads are added to `tables`, and a `share: "tenant"` fill may call it.
   */
  readonly functions?: readonly string[];
}

/** What `bsb.durableCached()` returns. */
export interface DurableCachedFunction<A extends readonly unknown[], R> {
  (...args: A): Promise<R>;
  /**
   * The same function for a session handle or the key `bsb.remote()` passed,
   * for a call inside a cache scope that can't read the request.
   */
  as(source: SessionHandle): (...args: A) => Promise<R>;
  /**
   * The same call, with whether the value came from a stale entry. A stale
   * entry is served while a refresh runs in the background, so check `stale`
   * before trusting a security-relevant field such as an authorization
   * version.
   */
  served(...args: A): Promise<DurableCachedServed<R>>;
}

/** What `DurableCachedFunction.served()` resolves to. */
export interface DurableCachedServed<R> {
  readonly value: R;
  /**
   * `true` when the entry was past `life.revalidate` and a background refresh
   * started; `false` for a fresh entry, a fill, or a call that read through.
   */
  readonly stale: boolean;
}

/**
 * Options of `bsb.cached({ durableReads })`: the reads of `ctx.db` are kept in
 * the durable store, so a cold page or a fresh instance answers them without
 * calling the database.
 */
export interface DurableReadsOptions<T extends string = string> {
  /**
   * Names the reads in the key and in reports. Required, as for
   * `bsb.durableCached()`; each table's reads add the table name.
   */
  readonly name: string;
  /**
   * Tables whose `db.$rpc()` reads are kept too, by tag. Without it a function
   * call goes to the database. Table reads need no declaration.
   */
  readonly tables?: readonly T[];
  /** As `DurableCachedOptions.life`. */
  readonly life?: { readonly revalidate?: number; readonly expire?: number };
  /** As `DurableCachedOptions.version`. */
  readonly version?: string;
}

interface CachedEntryOptions<T extends string = string> {
  /**
   * `cacheLife` for the entry. Pass a permission snapshot's lifetime as `stale`
   * so the entry goes stale with the snapshot too. `"max"` is `{ stale: 300,
   * revalidate: 2592000, expire: 31536000 }`, the profile of Next.js's
   * `cacheLife("max")`, for reads every write invalidates with `updateTag`; the
   * token cap of `capToToken` still applies.
   */
  readonly life?: CachedLife | "max";
  /**
   * Waits for a render stage before the entry's context resolves. It runs in
   * the calling component, never inside the `"use cache"` scope, where the
   * gates throw. Without Cache Components and Partial Prefetching it does
   * nothing and logs once in development.
   */
  readonly stage?: CachedStage;
  /** More tags for the entry, e.g. `snapshotTag(sub)` or `organization:<id>`. */
  readonly tags?: readonly string[];
  /**
   * Tables the entry reads, so the `updateTag` after a mutation drops it:
   * `bsb:<table>`, or with an active tenant `bsb:<table>@<tenant>` and
   * `bsb:<table>@*`, so other tenants' writes leave it cached.
   */
  readonly tables?: readonly T[];
  /**
   * A read set the entry reads (`reads.deals.board`): its tables are added to
   * `tables`. The `bsb:<table>` tags apply only to shared caches (`'use cache'`
   * and `'use cache: remote'`); a private cache is not invalidated by them.
   */
  readonly readSet?: ReadSet;
  /** With `tables`, also tags the row `bsb:<first table>:<id>`. */
  readonly id?: string | number;
}

export interface PrivateCachedOptions<T extends string = string>
  extends ScopeOptions, CachedEntryOptions<T> {
  /** Defaults to `"private"`. */
  readonly scope?: "private";
  /**
   * Keeps the reads of `ctx.db` in the durable cache store
   * (`bsb.durableCached()`'s store), per user, expired by writes to the table
   * they read. A stable `$rpc()` and a `$many()` batch are kept too when
   * `durableReads.tables` names the tables they read, one entry for the call. A
   * volatile function, a function call with no `durableReads.tables`, a
   * function source and raw SQL always reach the database. A failed call is not
   * stored.
   */
  readonly durableReads?: DurableReadsOptions<T>;
  /**
   * The handle `bsb.sessionHandle()` returned. The scope resolves the session
   * from it instead of reading the request.
   */
  readonly session?: SessionHandle;
  /**
   * The active tenant, as for `bsb.context({ tenant })`. Next.js keys the
   * private cache on your function's arguments, so take the tenant as an
   * argument and pass it through; never read it from anywhere else.
   */
  readonly tenant?: string;
}

export interface RemoteCachedOptions<
  T extends string = string,
> extends CachedEntryOptions<T> {
  readonly scope: "remote";
  /** The key `bsb.remote()` passed to the function. */
  readonly key: RemoteCacheKey;
}

export type CachedOptions<T extends string = string> =
  | PrivateCachedOptions<T>
  | RemoteCachedOptions<T>;

/**
 * Options of `bsb.public()`: the entry options of `bsb.cached()` without a
 * session, `stage` or scope, plus the tenant.
 */
export interface PublicCachedOptions<
  T extends string = string,
> extends CachedEntryOptions<T> {
  /**
   * The tenant the read is for, as for `bsb.context({ tenant })`. Next.js keys
   * a `"use cache"` entry on your function's arguments, so take the tenant as
   * an argument and pass it through; never read it from anywhere else.
   */
  readonly tenant?: string;
}

export type CurrentUserOptions<
  T extends string = string,
  S extends ReadSet = ReadSet,
> = CachedOptions<T> &
  Omit<CurrentUserCallOptions<S>, "tenant"> & {
    /**
     * Where to send the caller when `session_active()` is false, with
     * `?reason=session_not_found`, or `?reason=user_banned` for a banned user.
     * Without it the result has `sessionActive: false`, and the entry isn't
     * kept.
     */
    readonly redirect?: string;
    /**
     * The `reason` query value on the redirect, as in `VerifySessionOptions`.
     * Defaults to `session_not_found` and `user_banned`; `signedOut`, for a
     * caller `require: "user"` turns away, defaults to `signed_out`.
     */
    readonly reasons?: {
      readonly ended?: string;
      readonly banned?: string;
      readonly signedOut?: string;
    };
    /**
     * Keeps the wrapper's answer (data, reads, subject and permissions) in the
     * durable cache store, per user, session and tenant, expired by writes to
     * the tables the wrapper reads, so a cold page or a new instance skips the
     * call. A session that ended is served from the store for at most
     * `life.revalidate` seconds (default 30), unless `bsb.evictSession()` ran
     * for the user. Needs a shared durable cache store to help across
     * instances.
     */
    readonly durable?:
      | true
      | { readonly life?: { readonly revalidate?: number } };
  } & (
    | { readonly require?: undefined }
    | {
        /**
         * `"user"` sends a caller without a user session (signed out, an API
         * key or a service caller) to `redirect` too, with
         * `?reason=signed_out`, so the result is always an active user session.
         * Needs `redirect`.
         */
        readonly require: "user";
        readonly redirect: string;
      }
  );

/**
 * The second argument of `revalidateTag`: a `cacheLife` profile name or `{
 * expire }`.
 */
export type RevalidateProfile = string | { readonly expire?: number };

export interface NextCacheOptions {
  /**
   * How a mutation outside a Server Action (a route handler, a webhook) expires
   * its tags with `revalidateTag`. Defaults to `{ expire: 0 }`, so the next
   * read waits for fresh data; `'max'` serves the stale entry while it
   * revalidates.
   */
  readonly revalidate?: string | { readonly expire?: number };
}
