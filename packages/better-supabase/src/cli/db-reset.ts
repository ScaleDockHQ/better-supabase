import { join, relative } from "node:path";

import type { BaselineContext } from "./baseline/stack.ts";
import type { PgConnection } from "./db.ts";
import type { SupabaseConfig, TomlTable } from "./supabase-config.ts";

import { digest, hashFiles } from "./baseline/key.ts";
import { seedSources } from "./baseline/seeds.ts";
import { isLocalDatabaseUrl } from "./core/agent.ts";
import { CliError, errorText } from "./core/errors.ts";
import {
  getPolicyOf,
  refuseForbidden,
  requireStrategy,
} from "./database-policy.ts";
import {
  MAIN_DATABASE,
  MAINTENANCE_DATABASE,
  TEMPLATE_PREFIX,
  cloneDatabase,
  dropDatabase,
  listDatabases,
  reopenDatabase,
  swapDatabase,
  templateName,
} from "./database-template.ts";
import { connect } from "./db.ts";
import { migrationFiles } from "./in-stack-diff.ts";
import { getStackStatus } from "./stack-status.ts";
import { readSupabaseConfig, supabaseDir, tomlGet } from "./supabase-config.ts";
import { VERSION } from "./version.ts";

/*
 * Template resets stand in for a snapshot or template reset in the Supabase
 * CLI (supabase/cli#7900); remove them once `supabase db reset` can restore a
 * saved database.
 */

/** Bumped when the key covers other inputs, so an older template never matches. */
const TEMPLATE_FORMAT = 1;

/** Templates kept per stack: the current one and the one before it. */
export const DEFAULT_KEEP = 2;

/** How long a swap waits for the services that were connected to answer again. */
const READY_TIMEOUT_MS = 15_000;
const READY_POLL_MS = 100;

/**
 * One readiness check per service, made with the official client so the command
 * never builds Supabase requests itself.
 */
export interface StackProbe {
  readonly rest: () => Promise<boolean>;
  readonly auth: () => Promise<boolean>;
  readonly storage: () => Promise<boolean>;
}

export interface TemplateContext extends BaselineContext {
  readonly open: (url: string) => Promise<PgConnection>;
  readonly probe: (apiUrl: string, serviceKey: string) => Promise<StackProbe>;
}

/**
 * A relation that never exists: PostgREST answers 404 once its schema cache is
 * back.
 */
const PROBE_RELATION = "bsb_template_probe";

/** `@supabase/supabase-js` is an optional peer, so it loads only for a swap. */
async function clientProbe(
  apiUrl: string,
  serviceKey: string,
): Promise<StackProbe> {
  const { createClient } = await import("@supabase/supabase-js");

  const client = createClient(apiUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  return {
    // 503 while PostgREST has no connection or schema cache; 404 for the
    // missing relation once it has both.
    rest: async () => {
      const { status } = await client.from(PROBE_RELATION).select("*").limit(0);

      return status > 0 && status < 500;
    },
    auth: async () =>
      (await client.auth.admin.listUsers({ page: 1, perPage: 1 })).error ===
      null,
    storage: async () => (await client.storage.listBuckets()).error === null,
  };
}

/** What a seeded reset loads, which decides the template key. */
export interface SeedChoice {
  /** `--no-seed`: migrations only. */
  readonly seed: boolean;
  /** `--sql-paths`: other seed files than `[db.seed] sql_paths`. */
  readonly sqlPaths?: readonly string[];
}

export interface TemplateKey {
  readonly key: string;
  readonly name: string;
  readonly migrations: number;
  readonly seedFiles: number;
  readonly objects: number;
}

/** The running stack's connection details, from `supabase status --env`. */
export interface LocalTarget {
  readonly dbUrl: string;
  readonly adminUrl: string;
  readonly apiUrl: string | undefined;
  readonly serviceKey: string | undefined;
}

export function templateContext(
  base: BaselineContext,
  overrides: Partial<Pick<TemplateContext, "open" | "probe">> = {},
): TemplateContext {
  return {
    ...base,
    open: overrides.open ?? ((url) => connect(url)),
    probe: overrides.probe ?? clientProbe,
  };
}

/** `url` as the stack's superuser on `database`. */
export function superuserUrl(url: string, database: string): string {
  const parsed = new URL(url);
  parsed.username = "supabase_admin";
  parsed.pathname = `/${database}`;

  return parsed.toString();
}

function isTable(value: unknown): value is TomlTable {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

/** The local stack this checkout runs; fails for a database on another host. */
export async function localTarget(ctx: TemplateContext): Promise<LocalTarget> {
  const status = await getStackStatus(ctx.root, ctx.env);
  const values = status.ok ? status.status : {};
  const dbUrl = text(values["DB_URL"]);

  if (dbUrl === undefined) {
    throw new CliError(
      "supabase_cli_failed",
      "supabase status found no running stack. Start it with supabase start.",
      { suggestion: "supabase start" },
    );
  }

  if (!isLocalDatabaseUrl(dbUrl)) {
    throw new CliError(
      "invalid_value",
      "Template databases only live in a local stack.",
    );
  }

  return {
    dbUrl,
    adminUrl: superuserUrl(dbUrl, MAINTENANCE_DATABASE),
    apiUrl: text(values["API_URL"]),
    serviceKey: text(values["SERVICE_ROLE_KEY"]) ?? text(values["SECRET_KEY"]),
  };
}

/** `toml` with `[db.seed] sql_paths` replaced, for `--sql-paths`. */
function withSqlPaths(
  toml: SupabaseConfig | undefined,
  sqlPaths: readonly string[],
): SupabaseConfig | undefined {
  if (toml === undefined) {
    return undefined;
  }

  const document: TomlTable = toml.document;
  const db = tomlGet(document, ["db"]);
  const dbTable: TomlTable = isTable(db) ? db : {};
  const seed = tomlGet(dbTable, ["seed"]);
  const seedTable: TomlTable = isTable(seed) ? seed : {};

  return {
    ...toml,
    document: {
      ...document,
      db: { ...dbTable, seed: { ...seedTable, sql_paths: [...sqlPaths] } },
    },
  };
}

/**
 * The key of the database a reset would build: the migrations, the seed files,
 * the bucket folders' files and the bucket settings, each by content.
 */
export async function templateKey(
  root: string,
  choice: SeedChoice,
): Promise<TemplateKey> {
  const loaded = await readSupabaseConfig(root);

  const toml =
    choice.sqlPaths === undefined || choice.sqlPaths.length === 0
      ? loaded
      : withSqlPaths(loaded, choice.sqlPaths);

  const migrations = await hashFiles(
    root,
    await migrationFiles(root, supabaseDir(root)),
  );

  const sources = await seedSources(root, toml);
  const seeded = choice.seed ? await hashFiles(root, sources.files) : [];

  const buckets = JSON.stringify(
    tomlGet(toml?.document ?? {}, ["storage", "buckets"]) ?? {},
  );

  const key = digest([
    String(TEMPLATE_FORMAT),
    choice.seed ? "seed" : "no-seed",
    buckets,
    ...migrations.map((file) => `m ${file.file} ${file.sha256}`),
    ...seeded.map((file) => `s ${file.file} ${file.sha256}`),
  ]);

  return {
    key,
    name: templateName(key),
    migrations: migrations.length,
    seedFiles: choice.seed ? sources.sql.length : 0,
    objects: choice.seed ? sources.files.length - sources.sql.length : 0,
  };
}

interface TemplateNote {
  readonly key: string;
  readonly createdAt: string;
}

function parseNote(comment: string | undefined): TemplateNote | undefined {
  try {
    const parsed: unknown = JSON.parse(comment ?? "");

    return typeof parsed === "object" &&
      parsed !== null &&
      "key" in parsed &&
      typeof parsed.key === "string" &&
      "createdAt" in parsed &&
      typeof parsed.createdAt === "string"
      ? { key: parsed.key, createdAt: parsed.createdAt }
      : undefined;
  } catch {
    return undefined;
  }
}

export interface TemplateEntry {
  readonly name: string;
  readonly key: string | undefined;
  readonly createdAt: string | undefined;
  readonly bytes: number;
}

async function templates(
  connection: PgConnection,
): Promise<readonly TemplateEntry[]> {
  return (await listDatabases(connection.client, TEMPLATE_PREFIX)).map(
    (database) => {
      const note = parseNote(database.comment);

      return {
        name: database.name,
        key: note?.key,
        createdAt: note?.createdAt,
        bytes: database.bytes,
      };
    },
  );
}

async function withAdmin<T>(
  ctx: TemplateContext,
  target: LocalTarget,
  work: (connection: PgConnection) => Promise<T>,
): Promise<T> {
  const connection = await ctx.open(target.adminUrl);

  try {
    // A run that stopped mid-swap leaves the main database closed.
    if (await reopenDatabase(connection.client)) {
      ctx.log(`Opened ${MAIN_DATABASE} again; an earlier run had closed it.`);
    }

    return await work(connection);
  } finally {
    await connection.close().catch(() => undefined);
  }
}

export interface SaveResult {
  readonly template: string;
  readonly key: string;
  /** Older templates it dropped to keep `keep`. */
  readonly dropped: readonly string[];
  readonly ms: number;
}

/**
 * Copies the main database into the template for `key`, then drops the oldest
 * templates beyond `keep`. The services lose their sessions for the copy (about
 * a second) and reconnect.
 */
async function save(
  ctx: TemplateContext,
  connection: PgConnection,
  key: TemplateKey,
  keep: number,
): Promise<SaveResult> {
  const start = performance.now();
  await dropDatabase(connection.client, key.name);

  await cloneDatabase(connection.client, {
    source: MAIN_DATABASE,
    target: key.name,
    busySource: true,
    template: true,
    comment: JSON.stringify({
      key: key.key,
      createdAt: new Date().toISOString(),
      bsb: VERSION,
    }),
  });

  const dropped: string[] = [];
  const all = await templates(connection);

  for (const old of all
    .filter((each) => each.name !== key.name)
    .slice(Math.max(keep - 1, 0))) {
    await dropDatabase(connection.client, old.name);
    dropped.push(old.name);
  }

  ctx.log(`Saved ${key.name} from ${MAIN_DATABASE}.`);

  return {
    template: key.name,
    key: key.key,
    dropped,
    ms: Math.round(performance.now() - start),
  };
}

export interface SaveOptions extends SeedChoice {
  readonly keep?: number;
}

/** `db template save`: the main database as it is now becomes the template. */
export async function saveTemplate(
  ctx: TemplateContext,
  options: SaveOptions,
): Promise<SaveResult> {
  const target = await localTarget(ctx);
  const key = await templateKey(ctx.root, options);

  return withAdmin(ctx, target, (connection) =>
    save(ctx, connection, key, options.keep ?? DEFAULT_KEEP),
  );
}

export interface DropResult {
  readonly dropped: readonly string[];
}

/** `db template drop`: removes every template of this stack. */
export async function dropTemplates(ctx: TemplateContext): Promise<DropResult> {
  const target = await localTarget(ctx);

  return withAdmin(ctx, target, async (connection) => {
    const dropped: string[] = [];

    for (const template of await templates(connection)) {
      await dropDatabase(connection.client, template.name);
      dropped.push(template.name);
    }

    return { dropped };
  });
}

/** `db template ls`. */
export async function listTemplates(
  ctx: TemplateContext,
): Promise<readonly TemplateEntry[]> {
  const target = await localTarget(ctx);

  return withAdmin(ctx, target, (connection) => templates(connection));
}

type StorageObject = readonly [bucket: string, name: string, version: string];

const objectId = ([bucket, name, version]: StorageObject): string =>
  `${bucket}\u0000${name}\u0000${version}`;

/**
 * The Storage objects of the main database. `undefined` when the stack has no
 * Storage schema.
 */
async function storageObjects(
  ctx: TemplateContext,
  target: LocalTarget,
): Promise<readonly StorageObject[] | undefined> {
  const connection = await ctx.open(superuserUrl(target.dbUrl, MAIN_DATABASE));

  try {
    const { rows } = await connection.client.query<{
      readonly bucket: string;
      readonly name: string;
      readonly version: string | null;
    }>(
      `select bucket_id as bucket, name, coalesce(version, '') as version
         from storage.objects`,
    );

    return rows.map((row) => [row.bucket, row.name, row.version ?? ""]);
  } catch {
    return undefined;
  } finally {
    await connection.close().catch(() => undefined);
  }
}

/** The services whose sessions a swap ended, by their application name. */
export type StackService = "rest" | "auth" | "storage" | "realtime";

export function servicesOf(
  applications: readonly string[],
): readonly StackService[] {
  const found = new Set<StackService>();

  for (const name of applications) {
    const lower = name.toLowerCase();

    if (lower.startsWith("postgrest") || lower === "authenticator") {
      found.add("rest");
    } else if (lower === "supabase_auth_admin" || lower.startsWith("auth")) {
      found.add("auth");
    } else if (lower.includes("storage")) {
      found.add("storage");
    } else if (lower.includes("realtime")) {
      found.add("realtime");
    }
  }

  return [...found].toSorted();
}

/**
 * Waits until each service that lost its sessions answers a request that needs
 * the database. Realtime has no such request; it reconnects on its own within
 * about a second.
 */
async function waitForServices(
  ctx: TemplateContext,
  target: LocalTarget,
  services: readonly StackService[],
): Promise<readonly string[]> {
  const { apiUrl, serviceKey } = target;

  if (apiUrl === undefined || serviceKey === undefined) {
    return [];
  }

  const probe = await ctx.probe(apiUrl, serviceKey);
  const deadline = performance.now() + READY_TIMEOUT_MS;
  const late: string[] = [];

  for (const service of services) {
    if (service === "realtime") {
      continue;
    }

    const check = probe[service];

    for (;;) {
      const ready = await check().catch(() => false);

      if (ready) {
        break;
      }

      if (performance.now() > deadline) {
        late.push(service);
        break;
      }

      await new Promise<void>((resolve) => {
        setTimeout(resolve, READY_POLL_MS);
      });
    }
  }

  return late;
}

/**
 * The bucket seed files whose Storage rows the swap brought back while their
 * files were gone: the object was deleted or replaced after the template was
 * saved, and Storage deleted its file. `supabase seed buckets` uploads the
 * bucket folders again, so the rows and the files agree.
 */
async function restoreObjects(
  ctx: TemplateContext,
  target: LocalTarget,
  before: readonly StorageObject[] | undefined,
): Promise<{ readonly restored: number; readonly unknown: number }> {
  const after = await storageObjects(ctx, target);

  if (before === undefined || after === undefined) {
    return { restored: 0, unknown: 0 };
  }

  const kept = new Set(before.map(objectId));
  const missing = after.filter((object) => !kept.has(objectId(object)));

  if (missing.length === 0) {
    return { restored: 0, unknown: 0 };
  }

  const sources = await seedSources(
    ctx.root,
    await readSupabaseConfig(ctx.root),
  );

  const seeded = new Set(
    sources.buckets.flatMap((bucket) =>
      sources.files
        .map((file) => join(ctx.root, file))
        .filter((file) => file.startsWith(`${bucket.folder}/`))
        .map(
          (file) =>
            `${bucket.name}\u0000${relative(bucket.folder, file).replaceAll("\\", "/")}`,
        ),
    ),
  );

  const wanted = new Set(
    missing
      .map(([bucket, name]) => `${bucket}\u0000${name}`)
      .filter((id) => seeded.has(id)),
  );

  if (wanted.size > 0) {
    const seeded = await ctx.supabase(["seed", "buckets"], ctx.root, ctx.env);

    if (seeded.code !== 0) {
      ctx.log(
        `supabase seed buckets failed: ${seeded.stderr.trim() || `exit ${String(seeded.code)}`}`,
      );

      return { restored: 0, unknown: missing.length };
    }
  }

  return { restored: wanted.size, unknown: missing.length - wanted.size };
}

export interface ResetOptions extends SeedChoice {
  /** Run the Supabase CLI's reset even when a template matches. */
  readonly full?: boolean;
  readonly keep?: number;
}

export interface ResetResult {
  readonly mode: "template" | "reset";
  readonly key: string;
  readonly template: string;
  /** Why a full reset ran. */
  readonly reason?: string;
  /** The services that lost their sessions and answered again. */
  readonly services: readonly StackService[];
  /** Services that did not answer within 15 s of the swap. */
  readonly late: readonly string[];
  /** Bucket seed files uploaded again after the swap. */
  readonly restoredObjects: number;
  /** Storage rows the swap brought back without a seed file to upload. */
  readonly orphanObjects: number;
  readonly timings: Readonly<Record<string, number>>;
}

function resetArgs(options: ResetOptions): string[] {
  return [
    "db",
    "reset",
    "--yes",
    ...(options.seed ? [] : ["--no-seed"]),
    ...(options.sqlPaths ?? []).flatMap((path) => ["--sql-paths", path]),
  ];
}

/**
 * `db reset`: swaps the main database for a copy of the template that matches
 * the migrations, seeds and bucket files on disk, or runs `supabase db reset`
 * and saves a template when none matches. A real reset replaces the whole
 * cluster, so it always ends with a new template.
 */
export async function resetDatabase(
  ctx: TemplateContext,
  options: ResetOptions,
): Promise<ResetResult> {
  const timings: Record<string, number> = {};

  const timed = async <T>(label: string, run: () => Promise<T>): Promise<T> => {
    const start = performance.now();

    try {
      return await run();
    } finally {
      timings[label] = Math.round(performance.now() - start);
    }
  };

  const target = await timed("status", () => localTarget(ctx));

  // Both ways replace the whole database, the recorded policy included.
  const policy = await getPolicyOf(
    superuserUrl(target.dbUrl, MAIN_DATABASE),
    ctx.open,
  );

  requireStrategy(policy, "reconcile", "db reset");
  refuseForbidden(policy, "db reset", {
    dataLoss: ["replaces the database and every row in it"],
    accessWidening: [],
  });

  const key = await timed("key", () => templateKey(ctx.root, options));
  const keep = options.keep ?? DEFAULT_KEEP;

  if (options.full !== true) {
    const swapped = await withAdmin(ctx, target, async (connection) => {
      const found = (await templates(connection)).find(
        (each) => each.key === key.key,
      );

      if (found === undefined) {
        return null;
      }

      const before = await timed("storage", () => storageObjects(ctx, target));

      const ended = await timed("swap", () =>
        swapDatabase(connection.client, found.name),
      );

      return { template: found.name, before, ended: ended.ended };
    });

    if (swapped !== null) {
      const services = servicesOf(swapped.ended);

      const late = await timed("services", () =>
        waitForServices(ctx, target, services),
      );

      const objects = await timed("objects", () =>
        restoreObjects(ctx, target, swapped.before),
      );

      return {
        mode: "template",
        key: key.key,
        template: swapped.template,
        services,
        late,
        restoredObjects: objects.restored,
        orphanObjects: objects.unknown,
        timings,
      };
    }
  }

  const reason =
    options.full === true
      ? "--full"
      : "no template matches the migrations, seeds and bucket files";

  ctx.log(`Running supabase db reset (${reason}).`);

  const reset = await timed("reset", () =>
    ctx.supabase(resetArgs(options), ctx.root, ctx.env),
  );

  if (reset.code !== 0) {
    throw new CliError(
      "supabase_cli_failed",
      `supabase db reset failed: ${(reset.stderr || reset.stdout).trim()}`,
    );
  }

  // The reset replaced the cluster, and with it every template.
  const saved = await timed("save", () =>
    withAdmin(ctx, target, (connection) => save(ctx, connection, key, keep)),
  ).catch((cause: unknown) => {
    ctx.log(`Could not save a template: ${errorText(cause)}`);

    return null;
  });

  return {
    mode: "reset",
    key: key.key,
    template: saved?.template ?? key.name,
    reason,
    services: [],
    late: [],
    restoredObjects: 0,
    orphanObjects: 0,
    timings,
  };
}
