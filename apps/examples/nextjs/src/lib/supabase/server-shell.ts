import type { IdempotencyClaims, Result } from "better-supabase";
import type { NextActions, NextOptions } from "better-supabase/next";

import "server-only";
import { AsyncResult, ok } from "better-supabase";
import { permissionsAuthorizer } from "better-supabase/blocks/permissions";
import { createNext } from "better-supabase/next";
import { cacheIdempotency } from "better-supabase/server";

import { env } from "@/env";

import { catalog } from "../permission-catalog";
import { permissions } from "./blocks.config";
import { durableCacheStore } from "./durable-cache-store";
import { sharedCounters } from "./session-counters";
import { betterSupabaseShell } from "./shell";

const options: NextOptions = {
  // The browser client in `client.ts` sets the same `cookies.encode`.
  auth: { cookie: { encode: "tokens-only" } },
  debug: {
    enabled: env.EXPOSE_TESTING_API === "1",
    // First-request timings, read by the harness (`cold=` in the stats header).
    coldStart: env.EXPOSE_TESTING_API === "1",
    budget: { calls: 8, waves: 2 },
    route: "/api/bs-stats",
  },
  replicas: { pinMs: 5000 },
  durableCache: { store: durableCacheStore() },
  // The same counters as `server.ts`, so `/api/bs-sessions` counts both.
  sessions: { counters: sharedCounters() },
  authorizer: permissionsAuthorizer({
    permissions,
    catalog,
    load: myPermissions,
  }),
};

/**
 * `bsb` over the shell block set, for routes that need no other block. It has
 * its own session memo, so a route imports this or `server.ts`, not both.
 */
export const bsbShell = createNext(betterSupabaseShell, {
  ...options,
  ...idempotentActions(),
});

/**
 * The caller's keys from `my_permissions`, once per request. `context()`, not
 * `cached()`: route handlers and actions have no cache scope (`cacheLife()`
 * throws there, and the authorizer reported that as a 403).
 */
async function myPermissions(): Promise<readonly string[] | undefined> {
  const { db } = await bsbShell.context();
  const result = await db.permissions.permissions();

  return result.ok ? result.data.keys : undefined;
}

/**
 * Where actions with `idempotent` claim their submit keys: the `idempotency`
 * block's tables over the service connection the Workflow SDK shares. A form
 * that `experimental.useOffline` replays after a dropped connection, or a
 * double click, gets the first call's data back instead of writing twice.
 * Without `WORKFLOW_POSTGRES_URL` the keys live in the durable cache store
 * instead (`cacheIdempotency`), which waits up to ten seconds for a submit
 * another request is still running.
 */
function idempotentActions() {
  return {
    actions: {
      idempotency: env.WORKFLOW_POSTGRES_URL
        ? lazyIdempotency()
        : cacheIdempotency({ store: durableCacheStore(), wait: 10_000 }),
    } satisfies NextActions,
  };
}

/**
 * `createIdempotency` and the Postgres pool load on the first idempotent call,
 * so the routes that import this server and never submit one don't carry them.
 */
function lazyIdempotency(): IdempotencyClaims {
  let claims: Promise<Result<IdempotencyClaims>> | undefined;

  const load = async (): Promise<Result<IdempotencyClaims>> => {
    const [{ createIdempotency }, { requirePostgres }] = await Promise.all([
      import("better-supabase/blocks/queue"),
      import("@/features/developer/postgres"),
    ]);

    const connection = requirePostgres();

    return connection.ok
      ? ok(createIdempotency({ sql: connection.data.admin }))
      : connection;
  };

  const loaded = (): Promise<Result<IdempotencyClaims>> => {
    claims ??= load();

    return claims;
  };

  return {
    begin: (input) =>
      AsyncResult.from(async () => {
        const store = await loaded();

        return store.ok ? store.data.begin(input) : store;
      }),
    complete: (input) =>
      AsyncResult.from(async () => {
        const store = await loaded();

        return store.ok ? store.data.complete(input) : store;
      }),
    release: (input) =>
      AsyncResult.from(async () => {
        const store = await loaded();

        return store.ok ? store.data.release(input) : store;
      }),
  };
}
