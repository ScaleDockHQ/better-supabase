import { importOptionalPeer } from "../core/optional-peer.ts";

/**
 * The parts of `@supabase/lite` that `liteStack()` uses, typed structurally so
 * the optional peer stays out of the published types.
 */
export interface LiteConnection {
  createMigrator(sql: string): { migrate(): Promise<unknown> };
  translateDdl(sql: string): Promise<unknown>;
  transaction(statements: string[]): Promise<void>;
  close(): Promise<void>;
}

export interface PgliteConnection extends LiteConnection {
  /**
   * The PGlite instance: `exec` runs several statements, `query` returns `{
   * rows }`.
   */
  readonly driver: {
    exec(sql: string): Promise<unknown>;
    query(
      sql: string,
      params?: readonly unknown[],
    ): Promise<{ rows: unknown[] }>;
  };
}

export interface LiteStorageBucketConfig {
  readonly public?: boolean;
  readonly file_size_limit?: string;
  readonly allowed_mime_types?: readonly string[];
}

export interface LiteStorageConfig {
  readonly enabled: boolean;
  readonly file_size_limit?: string;
  readonly buckets?: Readonly<Record<string, LiteStorageBucketConfig>>;
}

export interface LiteObjectMetadata {
  readonly cacheControl: string;
  readonly contentLength: number;
  readonly size: number;
  readonly mimetype: string;
  readonly lastModified?: Date;
  readonly eTag: string;
  readonly contentRange?: string;
  readonly httpStatusCode?: number;
}

export interface LiteObjectResponse {
  readonly metadata: LiteObjectMetadata;
  readonly httpStatusCode: number;
  readonly body?: ReadableStream | Blob | Uint8Array;
}

export interface LiteStorageAdapter {
  readonly driver: unknown;
  getObject(
    bucketName: string,
    key: string,
    version: string | undefined,
    headers?: Readonly<Record<string, string | undefined>>,
  ): Promise<LiteObjectResponse>;
  uploadObject(
    bucketName: string,
    key: string,
    version: string | undefined,
    body: ReadableStream | Uint8Array | Blob,
    contentType: string,
    cacheControl: string,
  ): Promise<LiteObjectMetadata>;
  deleteObject(
    bucket: string,
    key: string,
    version: string | undefined,
  ): Promise<void>;
  deleteObjects(bucket: string, prefixes: readonly string[]): Promise<void>;
  copyObject(
    sourceBucket: string,
    source: string,
    version: string | undefined,
    destinationBucket: string,
    destination: string,
    destinationVersion: string | undefined,
  ): Promise<
    Pick<LiteObjectMetadata, "httpStatusCode" | "eTag" | "lastModified">
  >;
  headObject(
    bucket: string,
    key: string,
    version: string | undefined,
  ): Promise<LiteObjectMetadata>;
  privateAssetUrl(
    bucket: string,
    key: string,
    version: string | undefined,
  ): Promise<string>;
}

export interface LiteAppConfig {
  readonly connection: LiteConnection;
  readonly auth: {
    readonly enabled: boolean;
    readonly jwt_secret: string;
    readonly publishable_key?: string;
    readonly secret_key?: string;
  };
  readonly storage?: LiteStorageConfig;
}

export interface LiteApp {
  _storageAdapter?: LiteStorageAdapter;
  init(): Promise<unknown>;
  ensureSystemSchema?(): Promise<unknown>;
  fetch(request: Request): Promise<Response>;
}

export interface LiteRuntime {
  readonly App: new (config: LiteAppConfig) => LiteApp;
  readonly isExperimentalEnabled?: (feature: "storage" | "cloud") => boolean;
  readonly setExperimental?: (
    feature: "storage" | "cloud",
    enabled: boolean,
  ) => void;
  createPgliteConnection(): Promise<PgliteConnection>;
  createSqliteConnection(url: string): Promise<LiteConnection>;
}

export const LITE_INSTALL =
  "Supabase Lite is an optional peer: install it with `pnpm add -D @supabase/lite`";

/**
 * `@supabase/lite` is an optional peer, loaded through `importOptionalPeer` so
 * bundlers leave it out (a literal specifier, even in a `const`, is resolved by
 * Turbopack). A missing install returns `undefined` so callers can say how to
 * add it.
 */
export async function getLite(): Promise<LiteRuntime | undefined> {
  const [root, pg, sq] = await Promise.all([
    importOptionalPeer("@supabase/lite"),
    importOptionalPeer("@supabase/lite/pglite"),
    importOptionalPeer("@supabase/lite/sqlite"),
  ]);

  if (root === undefined || pg === undefined || sq === undefined) {
    return undefined;
  }

  // SAFETY: @supabase/lite 0.11 exports `App` and experimental feature toggles with this shape.
  const { App, isExperimentalEnabled, setExperimental } = root as {
    readonly App: LiteRuntime["App"];
    readonly isExperimentalEnabled?: LiteRuntime["isExperimentalEnabled"];
    readonly setExperimental?: LiteRuntime["setExperimental"];
  };

  // SAFETY: @supabase/lite/pglite 0.11 exports `createPgliteConnection`.
  const pglite = pg as { createPgliteConnection(): Promise<PgliteConnection> };

  // SAFETY: @supabase/lite/sqlite 0.11 exports `createConnection`.
  const sqlite = sq as {
    createConnection(config: { url: string }): Promise<LiteConnection>;
  };

  return {
    App,
    ...(isExperimentalEnabled === undefined ? {} : { isExperimentalEnabled }),
    ...(setExperimental === undefined ? {} : { setExperimental }),
    createPgliteConnection: () => pglite.createPgliteConnection(),
    createSqliteConnection: (url) => sqlite.createConnection({ url }),
  };
}

async function readBodyBytes(
  body: ReadableStream | Uint8Array | Blob,
): Promise<Uint8Array<ArrayBuffer>> {
  if (body instanceof Uint8Array) {
    const copy = new Uint8Array(new ArrayBuffer(body.byteLength));
    copy.set(body);

    return copy;
  }

  if (body instanceof Blob) {
    return new Uint8Array(await body.arrayBuffer());
  }

  const reader = body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;

  for (;;) {
    // SAFETY: Storage uploads stream Uint8Array chunks per the Fetch ReadableStream contract.
    const { done, value } = (await reader.read()) as {
      done: boolean;
      value?: Uint8Array;
    };

    if (done) {
      break;
    }

    if (value !== undefined) {
      chunks.push(value);
      total += value.byteLength;
    }
  }

  const out = new Uint8Array(new ArrayBuffer(total));
  let offset = 0;

  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }

  return out;
}

/** Attaches a `StorageAdapter` to `@supabase/lite`'s `App` instance. */
export function attachLiteStorageAdapter(
  app: LiteApp,
  adapter: LiteStorageAdapter,
): void {
  Object.defineProperty(app, "_storageAdapter", {
    value: adapter,
    writable: true,
    enumerable: true,
    configurable: true,
  });
}

/**
 * In-memory `StorageAdapter` for opt-in `@supabase/lite` Storage in tests so
 * bucket/object operations run without touching disk.
 */
export function createMemoryStorageAdapter(): LiteStorageAdapter {
  const objects = new Map<
    string,
    {
      readonly bytes: Uint8Array<ArrayBuffer>;
      readonly metadata: LiteObjectMetadata;
    }
  >();

  let sequence = 0;

  const baseKey = (bucket: string, key: string): string => `${bucket}/${key}`;

  const lookup = (
    bucket: string,
    key: string,
    version: string | undefined,
  ):
    | {
        readonly bytes: Uint8Array<ArrayBuffer>;
        readonly metadata: LiteObjectMetadata;
      }
    | undefined => {
    if (version !== undefined) {
      const versioned = objects.get(`${bucket}/${key}@${version}`);

      if (versioned !== undefined) {
        return versioned;
      }
    }

    return objects.get(baseKey(bucket, key));
  };

  return {
    driver: "memory",
    async uploadObject(
      bucket,
      key,
      version,
      body,
      contentType,
      cacheControl,
    ): Promise<LiteObjectMetadata> {
      const bytes = await readBodyBytes(body);
      sequence += 1;

      const metadata: LiteObjectMetadata = {
        cacheControl: cacheControl === "" ? "no-cache" : cacheControl,
        contentLength: bytes.byteLength,
        size: bytes.byteLength,
        mimetype: contentType === "" ? "application/octet-stream" : contentType,
        lastModified: new Date(),
        eTag: `"${String(bytes.byteLength)}-${String(sequence)}"`,
        httpStatusCode: 200,
      };

      const entry = { bytes, metadata };
      objects.set(baseKey(bucket, key), entry);

      if (version !== undefined) {
        objects.set(`${bucket}/${key}@${version}`, entry);
      }

      return metadata;
    },
    getObject(bucket, key, version): Promise<LiteObjectResponse> {
      const entry = lookup(bucket, key, version);

      if (entry === undefined) {
        return Promise.reject(new Error(`Object not found: ${bucket}/${key}`));
      }

      return Promise.resolve({
        metadata: entry.metadata,
        httpStatusCode: 200,
        body: new Blob([entry.bytes], { type: entry.metadata.mimetype }),
      });
    },
    headObject(bucket, key, version): Promise<LiteObjectMetadata> {
      const entry = lookup(bucket, key, version);

      if (entry === undefined) {
        return Promise.reject(new Error(`Object not found: ${bucket}/${key}`));
      }

      return Promise.resolve(entry.metadata);
    },
    deleteObject(bucket, key, version): Promise<void> {
      objects.delete(baseKey(bucket, key));

      if (version !== undefined) {
        objects.delete(`${bucket}/${key}@${version}`);
      }

      return Promise.resolve();
    },
    deleteObjects(bucket, prefixes): Promise<void> {
      for (const prefix of prefixes) {
        const keyPrefix = baseKey(bucket, prefix);

        for (const storedKey of [...objects.keys()]) {
          if (
            storedKey === keyPrefix ||
            storedKey.startsWith(`${keyPrefix}@`)
          ) {
            objects.delete(storedKey);
          }
        }
      }

      return Promise.resolve();
    },
    copyObject(
      sourceBucket,
      source,
      version,
      destinationBucket,
      destination,
      destinationVersion,
    ): Promise<
      Pick<LiteObjectMetadata, "httpStatusCode" | "eTag" | "lastModified">
    > {
      const entry = lookup(sourceBucket, source, version);

      if (entry === undefined) {
        return Promise.reject(
          new Error(`Object not found: ${sourceBucket}/${source}`),
        );
      }

      const bytes = new Uint8Array(new ArrayBuffer(entry.bytes.byteLength));
      bytes.set(entry.bytes);
      sequence += 1;

      const lastModified = new Date();

      const metadata: LiteObjectMetadata = {
        ...entry.metadata,
        lastModified,
        eTag: `"${String(bytes.byteLength)}-${String(sequence)}"`,
      };

      const copied = { bytes, metadata };
      objects.set(baseKey(destinationBucket, destination), copied);

      if (destinationVersion !== undefined) {
        objects.set(
          `${destinationBucket}/${destination}@${destinationVersion}`,
          copied,
        );
      }

      return Promise.resolve({
        httpStatusCode: 200,
        eTag: metadata.eTag,
        lastModified,
      });
    },
    privateAssetUrl(bucket, key): Promise<string> {
      return Promise.resolve(`memory://${bucket}/${key}`);
    },
  };
}

/**
 * The Supabase tables block policies are written on, which a Supabase project
 * always has and Lite does not: Realtime's `messages` with `topic()`, and
 * Storage's `objects`. Module files create their policies on them without a
 * guard. Workaround for supabase/supabase#54380: remove the shims once Supabase
 * Lite creates these tables.
 */
export const LITE_PLATFORM_SQL: Readonly<
  Record<"realtime" | "storage", string>
> = {
  realtime: `create schema if not exists realtime;
create table if not exists realtime.messages (
  id bigint generated always as identity primary key,
  topic text not null default '',
  extension text not null default 'broadcast',
  payload jsonb,
  private boolean default false,
  inserted_at timestamp not null default now()
);
alter table realtime.messages enable row level security;
create or replace function realtime.topic() returns text
language sql stable
as $$ select nullif(current_setting('realtime.topic', true), '') $$;`,
  storage: `create schema if not exists storage;
create table if not exists storage.objects (
  id uuid primary key default gen_random_uuid(),
  bucket_id text,
  name text,
  owner uuid,
  metadata jsonb
);
alter table storage.objects enable row level security;`,
};

/** The table of each schema a shim creates. */
const SHIM_TABLES = {
  realtime: "realtime.messages",
  storage: "storage.objects",
} as const;

/** The shims `parts` need: a platform table it uses and does not create itself. */
function platformShims(
  parts: readonly string[],
  storageEnabled: boolean,
): string[] {
  const schemas: readonly ("realtime" | "storage")[] = storageEnabled
    ? ["realtime"]
    : ["realtime", "storage"];

  return schemas
    .filter(
      (schema) =>
        parts.some((part) => new RegExp(`\\b${schema}\\.`, "u").test(part)) &&
        !parts.some((part) =>
          new RegExp(
            `create table (?:if not exists )?${SHIM_TABLES[schema].replace(".", "\\.")}\\b`,
            "iu",
          ).test(part),
        ),
    )
    .map((schema) => LITE_PLATFORM_SQL[schema]);
}

const isPglite = (connection: LiteConnection): boolean =>
  "driver" in connection;

/** Applies migrations, then declarative schemas, with Lite's migrator. */
export async function migrateLite(
  connection: LiteConnection,
  sql: readonly string[],
  options: { readonly storageEnabled?: boolean } = {},
): Promise<void> {
  const parts = sql.filter((part) => part.trim() !== "");

  const ddl = (
    isPglite(connection)
      ? [...platformShims(parts, options.storageEnabled === true), ...parts]
      : parts
  ).join("\n;\n");

  if (ddl !== "") {
    await connection.createMigrator(ddl).migrate();
  }
}

/** Runs seed SQL: as is on PGlite, translated to SQLite on `sqlite-postgres`. */
export async function seedLite(
  target:
    | { readonly driver: "pglite"; readonly connection: PgliteConnection }
    | {
        readonly driver: "sqlite-postgres";
        readonly connection: LiteConnection;
      },
  sql: string,
): Promise<void> {
  if (sql.trim() === "") {
    return;
  }

  if (target.driver === "pglite") {
    await target.connection.driver.exec(sql);

    return;
  }

  const { connection } = target;
  const translated = await connection.translateDdl(sql);

  const statements =
    typeof translated === "string"
      ? translated
      : typeof translated === "object" &&
          translated !== null &&
          "ddl" in translated &&
          typeof translated.ddl === "string"
        ? translated.ddl
        : "";

  if (statements !== "") {
    await connection.transaction([statements]);
  }
}
