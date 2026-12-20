import type { SupabaseClient } from "@supabase/supabase-js";

import { createClient } from "@supabase/supabase-js";

import type { BetterSupabase } from "../core/define.ts";
import type { BetterSupabaseEnv } from "../env/index.ts";
import type {
  LiteConnection,
  LiteStorageBucketConfig,
  LiteStorageConfig,
  PgliteConnection,
} from "../lite/runtime.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { TestUser } from "./as-user.ts";
import type { TestJwtClaims } from "./jwt.ts";

import { toBase64Url } from "../core/base64.ts";
import {
  LITE_INSTALL,
  attachLiteStorageAdapter,
  createMemoryStorageAdapter,
  getLite,
  migrateLite,
  seedLite,
} from "../lite/runtime.ts";
import { asUser } from "./as-user.ts";

export interface LiteStackBucketOptions {
  readonly public?: boolean;
  readonly fileSizeLimit?: string;
  readonly allowedMimeTypes?: readonly string[];
}

export interface LiteStackStorageOptions {
  readonly enabled?: boolean;
  readonly fileSizeLimit?: string;
  readonly buckets?: Readonly<Record<string, LiteStackBucketOptions>>;
}

export interface LiteStackOptions {
  /**
   * `sqlite-postgres` (default) stores data in in-memory SQLite and translates
   * your Postgres SQL, as `lite init` does. `pglite` runs real Postgres
   * in-process, with `rpc()` and `DEFAULT auth.uid()`.
   */
  readonly driver?: "sqlite-postgres" | "pglite";
  /**
   * Migration SQL, applied in order before `schemas`. DDL only; put rows in
   * `seed`.
   */
  readonly migrations?: readonly string[];
  /**
   * Declarative schema SQL (`supabase/schemas/*.sql`), applied after
   * `migrations`.
   */
  readonly schemas?: readonly string[];
  /** Seed SQL, run after the schema as the database owner (RLS does not apply). */
  readonly seed?: string | readonly string[];
  /** The shared HS256 secret. Defaults to a random one. */
  readonly jwtSecret?: string;
  /**
   * Opt into `@supabase/lite`'s experimental in-memory Storage API (`storage:
   * true` or bucket/limit settings). Off by default so stacks that do not test
   * Storage avoid enabling the experimental flag.
   */
  readonly storage?: boolean | LiteStackStorageOptions;
}

export interface LiteStack extends AsyncDisposable {
  /** A placeholder URL: requests never leave the process. */
  readonly url: string;
  readonly publishableKey: string;
  readonly secretKey: string;
  readonly jwtSecret: string;
  /**
   * Routes requests to the in-process Lite app. Pass it as `fetch` to
   * `createServer`.
   */
  readonly fetch: typeof globalThis.fetch;
  /**
   * The settings `createServer(betterSupabase, { env, backend: "lite", fetch
   * })` takes.
   */
  readonly env: BetterSupabaseEnv;
  /** Supabase-js with the publishable key, as an anonymous caller. */
  readonly supabase: SupabaseClient;
  /** Supabase-js with the secret key: bypasses RLS, for setup. */
  readonly admin: SupabaseClient;
  /**
   * A user with an HS256 token, as `asUser` signs it, whose clients route
   * through `fetch`.
   */
  asUser<M extends AnyModels, D, F extends AnyFunctions, E, C, P, B>(
    betterSupabase: BetterSupabase<M, D, F, E, C, P, B>,
    claims: TestJwtClaims,
  ): Promise<TestUser<M, F, E, B>>;
  /** Closes the database. */
  close(): Promise<void>;
}

const LITE_URL = "http://localhost:54321";

let activeStorageStacks = 0;
let storageOwnedByLiteStack = false;

function normalizeStorageConfig(
  storage: LiteStackOptions["storage"],
): LiteStorageConfig | undefined {
  if (storage === undefined || storage === false) {
    return undefined;
  }

  if (storage === true) {
    return { enabled: true };
  }

  if (storage.enabled === false) {
    return undefined;
  }

  const buckets =
    storage.buckets === undefined
      ? undefined
      : Object.fromEntries(
          Object.entries(storage.buckets).map(
            ([name, cfg]): [string, LiteStorageBucketConfig] => [
              name,
              {
                ...(cfg.public === undefined ? {} : { public: cfg.public }),
                ...(cfg.fileSizeLimit === undefined
                  ? {}
                  : { file_size_limit: cfg.fileSizeLimit }),
                ...(cfg.allowedMimeTypes === undefined
                  ? {}
                  : { allowed_mime_types: [...cfg.allowedMimeTypes] }),
              },
            ],
          ),
        );

  return {
    enabled: true,
    ...(storage.fileSizeLimit === undefined
      ? {}
      : { file_size_limit: storage.fileSizeLimit }),
    ...(buckets === undefined ? {} : { buckets }),
  };
}

function randomToken(bytes: number): string {
  return toBase64Url(crypto.getRandomValues(new Uint8Array(bytes)));
}

function list(value: string | readonly string[] | undefined): string[] {
  if (value === undefined) {
    return [];
  }

  return typeof value === "string" ? [value] : [...value];
}

/**
 * Supabase Lite in this process, for tests without Docker: an in-memory
 * database with your schema, Auth with fresh API keys, and supabase-js clients
 * whose requests go straight to Lite's `fetch` handler (no port).
 *
 * ```ts
 * await using stack = await liteStack({
 *   schemas: [await readFile("supabase/schemas/notes.sql", "utf8")],
 * });
 * const alice = await stack.asUser(betterSupabase, { sub: aliceId });
 * expect(await alice.db.notes.count().orThrow()).toBe(1);
 * ```
 */
export async function liteStack(
  options: LiteStackOptions = {},
): Promise<LiteStack> {
  const lite = await getLite();

  if (!lite) {
    throw new Error(`liteStack() needs @supabase/lite. ${LITE_INSTALL}`);
  }

  const driver = options.driver ?? "sqlite-postgres";
  const jwtSecret = options.jwtSecret ?? randomToken(32);
  const publishableKey = `sb_publishable_${randomToken(16)}`;
  const secretKey = `sb_secret_${randomToken(16)}`;

  let target:
    | { readonly driver: "pglite"; readonly connection: PgliteConnection }
    | {
        readonly driver: "sqlite-postgres";
        readonly connection: LiteConnection;
      };

  if (driver === "pglite") {
    target = { driver, connection: await lite.createPgliteConnection() };
  } else {
    target = {
      driver,
      connection: await lite.createSqliteConnection(":memory:"),
    };
  }

  const { connection } = target;
  const storageConfig = normalizeStorageConfig(options.storage);
  let acquiredStorage = false;

  const releaseStorage = (): void => {
    if (!acquiredStorage) {
      return;
    }

    acquiredStorage = false;
    activeStorageStacks = Math.max(0, activeStorageStacks - 1);

    if (activeStorageStacks === 0 && storageOwnedByLiteStack) {
      storageOwnedByLiteStack = false;
      lite.setExperimental?.("storage", false);
    }
  };

  try {
    if (storageConfig !== undefined) {
      if (lite.setExperimental === undefined) {
        throw new Error(
          "liteStack({ storage: true }) requires a @supabase/lite version with experimental Storage support.",
        );
      }

      if (activeStorageStacks === 0) {
        const alreadyEnabled = lite.isExperimentalEnabled?.("storage") === true;

        if (!alreadyEnabled) {
          lite.setExperimental("storage", true);
          storageOwnedByLiteStack = true;
        }
      }

      activeStorageStacks += 1;
      acquiredStorage = true;
    }

    const app = new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: jwtSecret,
        publishable_key: publishableKey,
        secret_key: secretKey,
      },
      ...(storageConfig === undefined ? {} : { storage: storageConfig }),
    });

    if (storageConfig !== undefined) {
      attachLiteStorageAdapter(app, createMemoryStorageAdapter());
    }

    await app.init();

    if (storageConfig !== undefined) {
      if (app.ensureSystemSchema === undefined) {
        throw new Error(
          "liteStack({ storage: true }) requires @supabase/lite App.ensureSystemSchema().",
        );
      }

      await app.ensureSystemSchema();
    }

    await migrateLite(
      connection,
      [...(options.migrations ?? []), ...(options.schemas ?? [])],
      { storageEnabled: storageConfig !== undefined },
    );

    for (const seed of list(options.seed)) {
      await seedLite(target, seed);
    }

    const fetch: typeof globalThis.fetch = (input, init) => {
      const request = new Request(input, init);

      if (storageConfig === undefined) {
        const { pathname } = new URL(request.url);

        if (pathname === "/storage/v1" || pathname.startsWith("/storage/v1/")) {
          return Promise.resolve(
            Response.json(
              {
                statusCode: "404",
                error: "Not Found",
                message:
                  "Storage is not enabled on this liteStack. Pass storage: true to liteStack() to enable it.",
              },
              { status: 404 },
            ),
          );
        }
      }

      return app.fetch(request);
    };

    const stateless = {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { fetch },
    };

    const close = async (): Promise<void> => {
      try {
        await connection.close();
      } finally {
        releaseStorage();
      }
    };

    return {
      url: LITE_URL,
      publishableKey,
      secretKey,
      jwtSecret,
      fetch,
      env: {
        url: LITE_URL,
        publishableKey,
        secretKey,
        secretKeys: { default: secretKey },
        jwksUrl: new URL(`${LITE_URL}/auth/v1/.well-known/jwks.json`),
        jwtSecret,
      },
      // oxlint-disable-next-line typescript/no-unsafe-assignment -- supabase-js infers `any` for the schema name without a Database type.
      supabase: createClient(LITE_URL, publishableKey, stateless),
      // oxlint-disable-next-line typescript/no-unsafe-assignment -- supabase-js infers `any` for the schema name without a Database type.
      admin: createClient(LITE_URL, secretKey, stateless),
      asUser: (betterSupabase, claims) =>
        asUser(betterSupabase, claims, {
          url: LITE_URL,
          publishableKey,
          alg: "HS256",
          jwtSecret,
          fetch,
        }),
      close,
      [Symbol.asyncDispose]: close,
    };
  } catch (error) {
    releaseStorage();
    await connection.close();
    throw error;
  }
}
