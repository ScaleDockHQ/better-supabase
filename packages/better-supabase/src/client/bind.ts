import type { SupabaseClient } from "@supabase/supabase-js";

import type { DataEngine } from "../bindings/data-engine.ts";
import type { GeneratedBlocks } from "../blocks/block-config.ts";
import type { BetterSupabase } from "../core/define.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { CoreDb, RepositoryOf } from "../core/repository-types.ts";
import type { BlockTenant } from "../core/tenant-source.ts";
import type { BetterQueries } from "../query/index.ts";
import type { TableModule } from "../schema/define.ts";
import type { AnyFunctions, AnyModels, TableKey } from "../schema/types.ts";
import type { AuthSnapshot, ClientAuth } from "./auth-store.ts";
import type { ClientPorts } from "./ports.ts";

import { userContext } from "../auth/impersonation.ts";
import { claimedTenant } from "../bindings/keys.ts";
import { hasAuthModule } from "../core/auth-module.ts";
import { provideLeanConnectionRuntime } from "../core/define-runtime.ts";
import { postgrestExecutor } from "../core/postgrest-executor.ts";
import { currentTenant } from "../core/tenant-source.ts";
import { createQueries } from "../query/queries.ts";
import { identityKey } from "../query/user-change.ts";
import { createAuthStore, signedOutAuthStore } from "./auth-store.ts";

provideLeanConnectionRuntime();

export type { AuthSnapshot, AuthUser, ClientAuth } from "./auth-store.ts";

export interface BetterClient<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
  X extends object = Record<never, never>,
> {
  /**
   * The definition the client was created from (schema metadata, specs, live
   * queries).
   */
  readonly betterSupabase: BetterSupabase<M, unknown, F, E, C, P, B>;
  readonly supabase: SupabaseClient;
  /** Repositories with the current session's actor and claims. */
  readonly db: CoreDb<M, F, E, SupabaseClient, B, X>;
  /**
   * The repository of one table module (`import { customers } from
   * "./tables/customers"`). With a schema that sets `lazyTables`, it also
   * registers the table, so a page carries only the tables it imports; a table
   * you embed with `with` must be imported and passed here first. Without
   * `lazyTables` it reads `db.<table>`.
   */
  readonly table: <K extends TableKey<M>>(
    table: TableModule<K>,
  ) => RepositoryOf<M, K, E>;
  /** TanStack Query option factories over `db`. */
  readonly queries: BetterQueries<M, E, F>;
  readonly auth: ClientAuth;
  /**
   * The platform services block controllers use: storage, shortcuts, files,
   * push, links.
   */
  readonly ports: ClientPorts;
  /**
   * `blockConfig` from `blocks.config.ts` (plain data, so the browser doesn't
   * bundle the blocks), when passed.
   */
  readonly blocks?: GeneratedBlocks;
  /**
   * The organization block hooks act in: the `organization` option, or the
   * session's organization claim.
   */
  readonly tenant?: BlockTenant;
  /** The data hooks' engine, when the `engine` option set one. */
  readonly engine?: DataEngine;
  /**
   * Stops following `supabase`'s session. Call it when the client goes away
   * before the app does: Fast Refresh, tests, a client per account.
   */
  readonly dispose: () => void;
}

export interface BindClientOptions {
  /**
   * `staleTime` for every query option in `queries`. Above zero, a remount or a
   * window focus reuses cached rows instead of refetching them.
   */
  readonly staleTime?: number;
  /**
   * Platform services for the block hooks. React Native apps pass
   * `nativePorts()` from `better-supabase/client/native`.
   */
  readonly ports?: ClientPorts;
  /**
   * `blockConfig` from `blocks.config.ts` (plain data, so the browser doesn't
   * bundle the blocks): the block hooks call the schema, function names and
   * topics `gen` wrote.
   */
  readonly blocks?: GeneratedBlocks;
  /**
   * The organization `db` and the hooks act in. Default the session's
   * organization claim; pass a function for one picked in the UI.
   */
  readonly organization?: BlockTenant;
  /**
   * Where the data hooks keep their reads; default one in memory. An engine
   * over a local database (`powersyncEngine`, `sqliteEngine`) also runs `db`
   * there.
   */
  readonly engine?: DataEngine;
  /**
   * Asks the sessions block's `bootstrap_<rpc>` wrapper whether a session that
   * signs in or loads from storage is still active, and signs out locally when
   * it says no, so a session ended on the server stops the app before its
   * access token expires. A failed call keeps the session. `schema` defaults to
   * the one `gen` recorded for the wrapper, else `better_supabase`, as on the
   * server.
   */
  readonly verifySession?: { readonly rpc: string; readonly schema?: string };
  /**
   * Reads the stored session again when the tab becomes visible, so a cookie
   * the server rotated or cleared (another tab, a Server Action, the proxy)
   * reaches `auth` without a reload. auth-js re-reads storage then too, but
   * reports nothing when the session is gone. Defaults to `true` in browsers.
   * Workaround for supabase/ssr#333.
   */
  readonly watchStorage?: boolean;
}

function contextOf(snapshot: AuthSnapshot): RequestContext {
  if (snapshot.status !== "signed-in") {
    return {
      actor: { id: "anon", kind: "anon", role: "anon" },
      claims: { role: "anon" },
    };
  }

  return userContext(snapshot.user, snapshot.claims);
}

/**
 * Repositories that follow `supabase`'s session, TanStack Query options and an
 * auth store, for a supabase-js client you created yourself.
 */
export function bindClient<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
  X extends object = Record<never, never>,
>(
  betterSupabase: BetterSupabase<M, D, F, E, C, P, B>,
  supabase: SupabaseClient,
  options: BindClientOptions = {},
): BetterClient<M, F, E, C, P, B, X> {
  let db: CoreDb<M, F, E, SupabaseClient, B, X> | undefined;
  let dbTenant: string | undefined;

  // A client built without the auth module has no session to follow, so the
  // store stays signed out and there is nothing to unsubscribe.
  const auth = hasAuthModule(supabase)
    ? createAuthStore(supabase.auth, {
        ...(options.watchStorage === undefined
          ? {}
          : { watchStorage: options.watchStorage }),
      })
    : signedOutAuthStore();

  // Registered first, so `db` follows the new caller before any other listener
  // reads it.
  auth.subscribe(() => {
    db = undefined;
    const snapshot = auth.current();
    const check = options.verifySession;

    if (check === undefined || snapshot.status !== "signed-in") {
      return;
    }

    const key = identityKey(snapshot);

    // Outside the auth callback: an Auth call awaited inside it stalls auth-js.
    setTimeout(() => {
      import("./verify-session.ts")
        .then(({ verifySession }) =>
          verifySession(supabase, {
            schema:
              check.schema ??
              betterSupabase.meta.bootstrap?.schema ??
              "better_supabase",
            rpc: check.rpc,
            isCurrent: () => {
              const current = auth.current();

              return (
                current.status === "signed-in" && identityKey(current) === key
              );
            },
          }),
        )
        .catch(() => undefined);
    }, 0);
  });

  // A local engine keeps one executor: its database outlives every `db`.
  const local = options.engine?.connect?.(
    postgrestExecutor(supabase, betterSupabase.executorOptions()),
  );

  const client: BetterClient<M, F, E, C, P, B, X> = {
    betterSupabase,
    supabase,
    ports: options.ports ?? {},
    ...(options.blocks === undefined ? {} : { blocks: options.blocks }),
    ...(options.engine === undefined ? {} : { engine: options.engine }),
    tenant:
      options.organization ??
      (() => claimedTenant(auth.current(), betterSupabase.meta)),
    get db() {
      // The block instances on `db` act in its context's tenant, so a switch
      // of the active organization gets a new `db`.
      const tenant = currentTenant(client.tenant);

      if (db === undefined || tenant !== dbTenant) {
        const context = contextOf(auth.current());
        dbTenant = tenant;
        // SAFETY: the connection runtime adds the helpers in X: none from the
        // lean runtime the browser installs, the extras from the full one.
        db = betterSupabase.connect(
          supabase,
          tenant === undefined || context.tenant !== undefined
            ? context
            : { ...context, tenant },
          local === undefined ? {} : { executor: local },
        ) as CoreDb<M, F, E, SupabaseClient, B, X>;
      }

      return db;
    },
    table: (table) => {
      if (betterSupabase.meta.lazyTables === true) {
        betterSupabase.registerTable(table);
      }

      return client.db.$table(table.key);
    },
    queries: createQueries(
      betterSupabase,
      () => client.db,
      options.staleTime === undefined ? {} : { staleTime: options.staleTime },
    ),
    dispose: () => {
      auth.dispose();
    },
    auth: { current: auth.current, subscribe: auth.subscribe },
  };

  return client;
}
