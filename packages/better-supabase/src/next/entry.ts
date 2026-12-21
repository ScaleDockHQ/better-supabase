import * as nextCache from "next/cache.js";
import { cacheLife } from "next/cache.js";
import { redirect } from "next/dist/client/components/redirect.js";

import type { AuthState } from "../auth/resolve.ts";
import type { AuthSession } from "../auth/view.ts";
import type { CacheScope, CachedOptions, CachedStage } from "./types.ts";

import { applyCacheTags } from "./cache-tags.ts";
import {
  cachedLife,
  recordTags,
  sessionIdTag,
  supportTag,
  tableTags,
} from "./cache.ts";

/** What `applyCacheEntry` reads from the scope's context. */
export interface CacheEntryScope<C, P> {
  readonly ctx: {
    readonly auth: AuthState<C, P>;
    readonly support?: { readonly session: { readonly id: string } } | null;
  };
  readonly view: AuthSession<C, P>;
  readonly scope: CacheScope;
  readonly tenant: string | undefined;
  readonly entry: CachedOptions;
  readonly userTags: (userId: string) => readonly string[];
  readonly warn: ((message: string) => void) | undefined;
}

/**
 * Frames of Next.js's cache wrapper, one per `"use cache"` function on the
 * stack.
 */
const CACHE_WRAPPER = /use-cache-wrapper/g;

let warnedNested = false;

/**
 * Best effort, development only: a second cache wrapper frame on the async
 * stack means this scope runs inside another one (see BS610). The stack format
 * is Next.js's, so a build that names its frames differently stays quiet.
 */
export function warnIfNested(
  warn: (message: string) => void,
  stack: string | undefined = new Error("scope").stack,
): void {
  if (warnedNested || (stack?.match(CACHE_WRAPPER)?.length ?? 0) < 2) {
    return;
  }

  warnedNested = true;
  warn(
    "bsb.cached() ran inside another cache scope. Private scopes don't nest and each one resolves the session again: call the inner function from the page, or pass the same bsb.sessionHandle() to both.",
  );
}

let warnedStage = false;

/**
 * Awaits `prefetch()` or `navigation()` for a `stage` option. A Next.js build
 * without the gates (no Cache Components, or before 16.3) skips it and logs
 * once. Call it from the component, before the cache scope's context resolves.
 */
export async function awaitStage(
  stage: CachedStage | undefined,
  warn?: (message: string) => void,
): Promise<void> {
  if (stage === undefined) {
    return;
  }

  const gate =
    stage === "navigation" ? nextCache.navigation : nextCache.prefetch;

  if (typeof gate !== "function") {
    if (warn && !warnedStage) {
      warnedStage = true;
      warn(
        `bsb.cached({ stage: "${stage}" }) does nothing: this Next.js build has no ${stage}() in next/cache. It needs Cache Components and Partial Prefetching.`,
      );
    }

    return;
  }

  try {
    await gate();
  } catch (cause) {
    // The gates throw inside a "use cache" scope; the read still runs.
    if (warn && !warnedStage) {
      warnedStage = true;
      warn(
        `bsb.cached({ stage: "${stage}" }) ran where ${stage}() is not allowed, such as inside a "use cache" function, so the stage was skipped: ${String(cause)}`,
      );
    }
  }
}

/** Sets `cacheLife` and the session, support, table and row tags of an entry. */
export function applyCacheEntry<C, P>(input: CacheEntryScope<C, P>): void {
  const { ctx, view, scope, tenant, entry } = input;

  if (input.warn) {
    warnIfNested(input.warn);
  }

  cacheLife(
    cachedLife(view, scope, entry.life, input.warn ? { warn: input.warn } : {}),
  );

  const tables = entry.tables ?? [];
  const first = tables[0];

  const claimed =
    ctx.auth.kind === "user" ? ctx.auth.claims["session_id"] : undefined;

  const sessionId = typeof claimed === "string" ? claimed : undefined;

  const tagOptions = tenant === undefined ? {} : { tenant };

  const tags = [
    ...(view.kind === "user" ? input.userTags(view.user.id) : []),
    ...(sessionId === undefined ? [] : [sessionIdTag(sessionId)]),
    ...(ctx.support ? [supportTag(ctx.support.session.id)] : []),
    ...(entry.tags ?? []),
    ...tables.flatMap((table) => tableTags(table, tagOptions)),
    ...(first !== undefined && entry.id !== undefined
      ? recordTags(first, entry.id, tagOptions)
      : []),
  ];

  if (tags.length > 0) {
    applyCacheTags(tags);
  }
}

/**
 * What `bsb.currentUser()` does with an ended session, or with a caller without
 * a user session under `require: "user"` (`signedOut`): the entry isn't kept,
 * and the caller goes to `redirect` with the reason, when the call names one.
 */
export function endCurrentUser<R extends { readonly endReason: string | null }>(
  result: R,
  options: {
    readonly redirect?: string | undefined;
    readonly reasons?: {
      readonly ended?: string;
      readonly banned?: string;
      readonly signedOut?: string;
    };
  },
  signedOut = false,
): R {
  if (signedOut && options.redirect === undefined) {
    throw new TypeError(
      'better-supabase: bsb.currentUser({ require: "user" }) needs redirect',
    );
  }

  cacheLife({ stale: 0, revalidate: 0, expire: 0 });

  if (options.redirect !== undefined) {
    const reason = signedOut
      ? (options.reasons?.signedOut ?? "signed_out")
      : result.endReason === "user_banned"
        ? (options.reasons?.banned ?? "user_banned")
        : (options.reasons?.ended ?? "session_not_found");

    redirect(`${options.redirect}?reason=${encodeURIComponent(reason)}`);
  }

  return result;
}
