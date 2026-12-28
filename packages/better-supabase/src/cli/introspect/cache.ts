import { createHash } from "node:crypto";
import {
  mkdir,
  readFile,
  rename,
  rm,
  utimes,
  writeFile,
} from "node:fs/promises";
import { dirname, resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { ContractStorage } from "../contract/storage.ts";
import type { IntrospectionSource } from "./source.ts";
import type { Snapshot } from "./types.ts";

import { configImportsKey } from "../cache/config-imports.ts";
import { CACHE_DIR } from "../cache/store.ts";
import { generatorHash } from "../sql/generator-hash.ts";
import { VERSION } from "../version.ts";
import { catalogFingerprint } from "./fingerprint.ts";
import { typegenVersion } from "./typegen-version.ts";

export { CACHE_DIR } from "../cache/store.ts";

const sha256 = (text: string): string =>
  createHash("sha256").update(text).digest("hex");

interface CacheEntry {
  readonly key: string;
  readonly snapshot: Snapshot;
}

function isEntry(value: unknown): value is CacheEntry {
  return (
    typeof value === "object" &&
    value !== null &&
    "key" in value &&
    typeof value.key === "string" &&
    "snapshot" in value &&
    typeof value.snapshot === "object"
  );
}

/** The snapshot stored at `file` under `key`, else what `read` returns. */
async function cachedSnapshot(
  file: string,
  key: string,
  read: () => Promise<Snapshot>,
): Promise<Snapshot> {
  const cached: unknown = await readFile(file, "utf-8")
    .then((text): unknown => JSON.parse(text))
    .catch(() => undefined);

  if (isEntry(cached) && cached.key === key) {
    // The cache keeps the snapshots used last (`pruneCache`), so a read counts.
    const now = new Date();
    await utimes(file, now, now).catch(() => undefined);

    return cached.snapshot;
  }

  const snapshot = await read();
  const entry: CacheEntry = { key, snapshot };
  await writeAtomic(file, JSON.stringify(entry)).catch(() => undefined);

  return snapshot;
}

/**
 * Calls `read`, or returns the snapshot cached under `root` for the same SQL
 * files, `inputs`, config imports and CLI. The files decide the result, so an
 * unchanged project skips the replay as well as the introspection.
 */
export async function cachedReplay(
  root: string,
  files: readonly { readonly path: string; readonly sql: string }[],
  inputs: unknown,
  read: () => Promise<Snapshot>,
): Promise<Snapshot> {
  const key = sha256(
    JSON.stringify([
      VERSION,
      await generatorHash(),
      await typegenVersion(),
      configImportsKey(root),
      inputs,
      files.map((file) => [file.path, sha256(file.sql)]),
    ]),
  );

  return cachedSnapshot(
    resolve(root, CACHE_DIR, "snapshot-sql.json"),
    key,
    read,
  );
}

/**
 * Calls `read`, or returns the snapshot cached under `root` when the catalog
 * fingerprint, the `inputs` (schemas and hooks), the relevant config imports,
 * the CLI version, the generator implementation fingerprint and the installed
 * typegen version all match. One file per source keeps the cache from growing.
 * A source that cannot report a fingerprint is read every time.
 */
export async function cachedIntrospect(
  root: string,
  source: IntrospectionSource,
  inputs: unknown,
  read: () => Promise<Snapshot>,
): Promise<Snapshot> {
  const fingerprint = await catalogFingerprint(source.queryable).catch(
    () => undefined,
  );

  if (fingerprint === undefined) {
    return read();
  }

  const key = sha256(
    JSON.stringify([
      VERSION,
      await generatorHash(),
      await typegenVersion(),
      configImportsKey(root),
      source.describe,
      inputs,
      fingerprint,
    ]),
  );

  return cachedSnapshot(
    resolve(
      root,
      CACHE_DIR,
      `snapshot-${sha256(source.describe).slice(0, 16)}.json`,
    ),
    key,
    read,
  );
}

/** The text stored at `file` under `key`, else what `produce` returns. */
async function cachedText(
  file: string,
  key: string,
  produce: () => Promise<string> | string,
): Promise<string> {
  const cached: unknown = await readFile(file, "utf-8")
    .then((text): unknown => JSON.parse(text))
    .catch(() => undefined);

  if (
    typeof cached === "object" &&
    cached !== null &&
    "key" in cached &&
    cached.key === key &&
    "contents" in cached &&
    typeof cached.contents === "string"
  ) {
    return cached.contents;
  }

  const contents = await produce();
  await writeAtomic(file, JSON.stringify({ key, contents })).catch(
    () => undefined,
  );

  return contents;
}

/**
 * Calls `produce`, or returns the `database.types.ts` cached under `root` for
 * the same `inputs`, config imports, CLI version, generator implementation
 * fingerprint and installed typegen version. Typegen and oxfmt are most of a
 * `gen` run on a large schema, and their output only depends on the inputs.
 */
export async function cachedDatabaseTypes(
  root: string,
  inputs: unknown,
  produce: () => Promise<string>,
): Promise<string> {
  const key = sha256(
    JSON.stringify([
      VERSION,
      await generatorHash(),
      await typegenVersion(),
      configImportsKey(root),
      inputs,
    ]),
  );

  return cachedText(
    resolve(root, CACHE_DIR, "database-types.json"),
    key,
    produce,
  );
}

/** A digest per half of the snapshot, to key a cache on without hashing twice. */
export const snapshotDigests = (
  snapshot: Snapshot,
): { readonly generator: string; readonly extras: string } => ({
  generator: sha256(JSON.stringify(snapshot.generator)),
  extras: sha256(JSON.stringify(snapshot.extras)),
});

/** Hashes this process computed, for `gen --watch`. */
const storageMemory = new Map<string, ContractStorage>();

/**
 * Calls `produce`, or returns the storage half of the contract cached in this
 * process or under `root` for the same `inputs`, CLI version and generator
 * implementation. The inputs name the snapshot by its digests and the scope as
 * plain JSON.
 */
export async function cachedStorage(
  root: string,
  inputs: unknown,
  produce: () => ContractStorage,
): Promise<ContractStorage> {
  const key = sha256(JSON.stringify([VERSION, await generatorHash(), inputs]));
  const held = storageMemory.get(key);

  if (held !== undefined) {
    return held;
  }

  const contents = await cachedText(
    resolve(root, CACHE_DIR, "contract-storage.json"),
    key,
    () => JSON.stringify(produce()),
  );

  // SAFETY: only the call above writes this file, and the key holds the CLI
  // version and a hash of its code, so the shape is this version's.
  const storage = JSON.parse(contents) as ContractStorage;
  storageMemory.set(key, storage);

  return storage;
}

/**
 * JSON for the resolved config with each function as its source text, so
 * generators and plugins count toward the key. Options a factory closes over
 * are invisible here, which is why the key also takes the config file's text.
 */
function configJson(config: ResolvedConfig): string {
  return JSON.stringify(config, (_key, value: unknown) =>
    typeof value === "function"
      ? String(value)
      : typeof value === "bigint"
        ? `${value}n`
        : value,
  );
}

/**
 * The key of the module the content mapper serves: the CLI version, the
 * installed typegen version, the config (resolved, and the text of its file)
 * and the snapshot. `gen` and the mapper compute the same key, so a `gen` run
 * warms the mapper.
 */
export async function typesModuleKey(
  config: ResolvedConfig,
  configText: string | undefined,
  snapshot: Snapshot,
): Promise<string> {
  return sha256(
    JSON.stringify([
      VERSION,
      await generatorHash(),
      await typegenVersion(),
      configImportsKey(config.root),
      configText ?? null,
      sha256(configJson(config)),
      sha256(JSON.stringify(snapshot)),
    ]),
  );
}

const typesModuleFile = (root: string, output: string): string =>
  resolve(root, CACHE_DIR, `types-${sha256(output).slice(0, 16)}.json`);

async function readTypesModule(
  root: string,
  output: string,
): Promise<{ readonly key: string; readonly contents: string } | undefined> {
  const cached: unknown = await readFile(typesModuleFile(root, output), "utf-8")
    .then((text): unknown => JSON.parse(text))
    .catch(() => undefined);

  return typeof cached === "object" &&
    cached !== null &&
    "key" in cached &&
    typeof cached.key === "string" &&
    "contents" in cached &&
    typeof cached.contents === "string"
    ? { key: cached.key, contents: cached.contents }
    : undefined;
}

/**
 * Stores the module the content mapper serves for `output`, and returns whether
 * it replaced one under another key. One file per generated module keeps the
 * cache from growing.
 */
export async function storeTypesModule(
  root: string,
  output: string,
  key: string,
  contents: string,
): Promise<boolean> {
  const previous = await readTypesModule(root, output);

  if (previous?.key === key) {
    return false;
  }

  await writeAtomic(
    typesModuleFile(root, output),
    JSON.stringify({ key, contents }),
  ).catch(() => undefined);

  return true;
}

/**
 * Calls `produce`, or returns the module cached for `output` under the same
 * `key` (see `typesModuleKey`).
 */
export async function cachedTypesModule(
  root: string,
  output: string,
  key: string,
  produce: () => Promise<string>,
): Promise<string> {
  const cached = await readTypesModule(root, output);

  if (cached?.key === key) {
    return cached.contents;
  }

  const contents = await produce();
  await writeAtomic(
    typesModuleFile(root, output),
    JSON.stringify({ key, contents }),
  ).catch(() => undefined);

  return contents;
}

/**
 * The module last cached for `output`, whatever its key: what the content
 * mapper serves while the schema source can't be read.
 */
export async function lastTypesModule(
  root: string,
  output: string,
): Promise<string | undefined> {
  return (await readTypesModule(root, output))?.contents;
}

/**
 * Writes through a temporary file, so a concurrent reader never sees half a
 * file.
 */
export async function writeAtomic(
  file: string,
  contents: string,
): Promise<void> {
  await mkdir(dirname(file), { recursive: true });
  const temporary = `${file}.${process.pid}-${crypto.randomUUID()}.tmp`;

  try {
    await writeFile(temporary, contents);
    await rename(temporary, file);
  } catch (cause) {
    await rm(temporary, { force: true });
    throw cause;
  }
}
