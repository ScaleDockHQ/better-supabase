import type { Session, SupabaseClient } from "@supabase/supabase-js";

import type { DataEngine } from "../bindings/data-engine.ts";
import type { GeneratedBlocks } from "../blocks/block-config.ts";
import type { BetterSupabase } from "../core/define.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { CoreDb, RepositoryOf } from "../core/repository-types.ts";
import type { BlockTenant } from "../core/tenant-source.ts";
import type { BetterQueries } from "../query/index.ts";
import type { TableModule } from "../schema/define.ts";
import type { AnyFunctions, AnyModels, TableKey } from "../schema/types.ts";
import type { ClientPorts } from "./ports.ts";

import { userContext } from "../auth/impersonation.ts";
import { claimedTenant } from "../bindings/keys.ts";
import { hasAuthModule } from "../core/auth-module.ts";
import { decodeJwtPayload } from "../core/base64.ts";
import { provideLeanConnectionRuntime } from "../core/define-runtime.ts";
import { postgrestExecutor } from "../core/postgrest-executor.ts";
import { currentTenant } from "../core/tenant-source.ts";
import { createQueries } from "../query/queries.ts";
import { identityKey } from "../query/user-change.ts";

provideLeanConnectionRuntime();

export interface AuthUser {
  readonly id: string;
  readonly email?: string;
  readonly role?: string;
}

/**
 * What the UI needs to know. Claims are decoded, not verified: RLS enforces
 * access. A token refresh that changes only `exp`, `iat`, `nbf` or `jti` keeps
 * the previous snapshot, so read expiry from the session, not here.
 */
export type AuthSnapshot =
  | { readonly status: "loading"; readonly user: null; readonly claims: null }
  | {
      readonly status: "signed-out";
      readonly user: null;
      readonly claims: null;
    }
  | {
      readonly status: "signed-in";
      readonly user: AuthUser;
      readonly claims: Readonly<Record<string, unknown>>;
    };

export interface ClientAuth {
  readonly current: () => AuthSnapshot;
  /** `useSyncExternalStore`-compatible. */
  readonly subscribe: (listener: () => void) => () => void;
}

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

const LOADING: AuthSnapshot = { status: "loading", user: null, claims: null };

const SIGNED_OUT: AuthSnapshot = {
  status: "signed-out",
  user: null,
  claims: null,
};

/**
 * `session.user`, or `undefined` when auth-js put its placeholder there: with
 * `tokens-only` cookies and no user in `userStorage`, reading `id` throws.
 */
function storedUser(session: Session): Session["user"] | undefined {
  try {
    return typeof session.user.id === "string" ? session.user : undefined;
  } catch {
    return undefined;
  }
}

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

function snapshotOf(session: Session | null): AuthSnapshot {
  if (!session) {
    return SIGNED_OUT;
  }

  const claims = decodeJwtPayload(session.access_token) ?? {};
  const stored = storedUser(session);
  const id = text(claims["sub"]) ?? stored?.id;

  if (id === undefined) {
    return SIGNED_OUT;
  }

  const email = text(claims["email"]) ?? text(stored?.email);
  const role = text(claims["role"]) ?? text(stored?.role);

  return {
    status: "signed-in",
    user: { id, ...(email ? { email } : {}), ...(role ? { role } : {}) },
    claims,
  };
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
  let snapshot: AuthSnapshot = LOADING;
  let db: CoreDb<M, F, E, SupabaseClient, B, X> | undefined;
  let dbTenant: string | undefined;
  const listeners = new Set<() => void>();

  // A client built without the auth module has no session to follow, so the
  // snapshot starts signed out and there is nothing to unsubscribe.
  const followsAuth = hasAuthModule(supabase);

  if (!followsAuth) {
    snapshot = snapshotOf(null);
  }

  const onChange = (_event: unknown, session: Session | null): void => {
    const next = snapshotOf(session);

    const check = options.verifySession;

    // Outside the auth callback: an Auth call awaited inside it stalls auth-js.
    if (
      check !== undefined &&
      next.status === "signed-in" &&
      (snapshot.status !== "signed-in" ||
        identityKey(next) !== identityKey(snapshot))
    ) {
      const key = identityKey(next);

      setTimeout(() => {
        import("./verify-session.ts")
          .then(({ verifySession }) =>
            verifySession(supabase, {
              schema:
                check.schema ??
                betterSupabase.meta.bootstrap?.schema ??
                "better_supabase",
              rpc: check.rpc,
              isCurrent: () =>
                snapshot.status === "signed-in" &&
                identityKey(snapshot) === key,
            }),
          )
          .catch(() => undefined);
      }, 0);
    }

    // A refresh only moves the time claims: keeping the snapshot keeps `db`
    // and spares every `useAuth` consumer a render once an hour.
    if (
      next.status === snapshot.status &&
      identityKey(next) === identityKey(snapshot)
    ) {
      return;
    }

    snapshot = next;
    db = undefined;

    for (const listener of listeners) {
      listener();
    }
  };

  const subscription = followsAuth
    ? supabase.auth.onAuthStateChange(onChange)
    : undefined;

  const reread = (): void => {
    if (document.visibilityState === "hidden") {
      return;
    }

    supabase.auth.getSession().then(
      ({ data }) => {
        onChange("STORAGE", data.session);
      },
      () => undefined,
    );
  };

  const watchesStorage =
    followsAuth &&
    (options.watchStorage ?? true) &&
    typeof document !== "undefined";

  if (watchesStorage) {
    document.addEventListener("visibilitychange", reread);
  }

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
      (() => claimedTenant(snapshot, betterSupabase.meta)),
    get db() {
      // The block instances on `db` act in its context's tenant, so a switch
      // of the active organization gets a new `db`.
      const tenant = currentTenant(client.tenant);

      if (db === undefined || tenant !== dbTenant) {
        const context = contextOf(snapshot);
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
      subscription?.data.subscription.unsubscribe();

      if (watchesStorage) {
        document.removeEventListener("visibilitychange", reread);
      }

      listeners.clear();
    },
    auth: {
      current: () => snapshot,
      subscribe: (listener) => {
        listeners.add(listener);

        return () => {
          listeners.delete(listener);
        };
      },
    },
  };

  return client;
}
