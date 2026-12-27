import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { readdir, readFile } from "node:fs/promises";
import { extname, isAbsolute, posix, relative, resolve, sep } from "node:path";

import type { PlannedFile, Removal } from "../core/files.ts";

import { blockFileState } from "../../sql/index.ts";
import { byCodePoint } from "../compare.ts";
import { HAND_EDITED, ownedByUs } from "../core/files.ts";
import { sourceFileState } from "../core/source-hash.ts";
import { CACHE_DIR, writeAtomic } from "../introspect/cache.ts";
import { GENERATED_HEADER } from "./emit.ts";

/** Current portable manifest format version. */
export const MANIFEST_VERSION = 2;

/**
 * Portable, versioned manifest outside local caches (`node_modules/.cache`),
 * tracking generated relative paths, content hashes and producing tasks.
 */
export const MANIFEST_FILE = ".better-supabase/gen-manifest.json";

/** Legacy v1 manifest path kept read-only for seamless migration. */
const LEGACY_MANIFEST = `${CACHE_DIR}/gen-manifest.json`;

/** Extensions covered by the clean-checkout stale scan. */
const SCAN_EXTENSIONS = new Set([
  ".ts",
  ".mts",
  ".cts",
  ".js",
  ".mjs",
  ".cjs",
  ".json",
  ".sql",
]);

/** Directories never traversed during clean-checkout stale scans. */
const SKIP_DIRS = new Set([
  "node_modules",
  ".git",
  ".better-supabase",
  "migrations",
  "dist",
  ".next",
  ".turbo",
]);

export interface ManifestEntry {
  /** POSIX relative path from the project root. */
  readonly path: string;
  /** `sha256:<hex>` of the normalized file contents as last generated. */
  readonly hash: string;
  /** The task or owner that produced this file (for partial-run retention). */
  readonly task: string;
}

export interface GenManifest {
  readonly version: typeof MANIFEST_VERSION;
  readonly entries: readonly ManifestEntry[];
}

export interface LeftoverOptions {
  /**
   * Tasks executed in this run. Unselected tasks' manifest entries are retained
   * and never flagged as leftovers.
   */
  readonly selectedTasks?: ReadonlySet<string>;
  /**
   * Additional directories to scan recursively on clean checkout (for example
   * retired output subfolders, shared monorepo SQL folders or `--out` trees).
   */
  readonly scanRoots?: readonly string[];
  /**
   * Directories allowed to hold managed files (defaults to `[root]`, extended
   * with shared monorepo roots when configured).
   */
  readonly allowedRoots?: readonly string[];
  /**
   * Directories skipped during clean-checkout stale scans (for example sibling
   * task output trees such as `sql` or `gen api` under the same root).
   */
  readonly excludeDirs?: readonly string[];
  /**
   * Isolated `--out` mode: does not read or write the project manifest, and
   * scans only the isolated output tree.
   */
  readonly isolated?: boolean;
  /**
   * Whether to walk output directories on clean checkouts for unmanaged
   * generated leftovers. Defaults to `true`; pass `false` for tasks that only
   * remove previously manifest-tracked entries.
   */
  readonly scan?: boolean;
}

export const manifestPath = (root: string, path: string): string =>
  relative(root, resolve(root, path)).split(sep).join("/");

/** Normalized SHA-256 content hash (`sha256:<hex>`), ignoring CRLF vs LF. */
export const contentHash = (contents: string): string =>
  `sha256:${createHash("sha256")
    .update(contents.replaceAll("\r\n", "\n"))
    .digest("hex")}`;

function isInsideAny(
  absolutePath: string,
  allowedRoots: readonly string[],
): boolean {
  return allowedRoots.some((allowed) => {
    const rel = relative(allowed, absolutePath);

    return rel !== "" && !rel.startsWith("..") && !isAbsolute(rel);
  });
}

/** Whether `relPath` or `contents` belongs to a database migration. */
function isMigrationFile(relPath: string, contents?: string): boolean {
  const normalized = relPath.split(sep).join("/");

  return (
    /(?:^|\/)migrations\//.test(normalized) ||
    (contents !== undefined && /^-- @bsb-migration\b/m.test(contents))
  );
}

/**
 * The `$schema` of a config file, which a person writes; up to 0.127 with
 * `-v1`.
 */
const CONFIG_SCHEMA = /\/config(?:-v1)?\.json$/;

function isGeneratedJson(text: string): boolean {
  let parsed: unknown;

  try {
    parsed = JSON.parse(text);
  } catch {
    return false;
  }

  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    return false;
  }

  // SAFETY: verified non-null, non-array object immediately above.
  const record = parsed as Record<string, unknown>;

  return (
    (typeof record["$comment"] === "string" && ownedByUs(record["$comment"])) ||
    record["x-generated-by"] === "better-supabase" ||
    (typeof record["$schema"] === "string" &&
      record["$schema"].includes("better-supabase") &&
      !CONFIG_SCHEMA.test(record["$schema"]))
  );
}

function isGeneratedSql(text: string): boolean {
  return (
    !/^-- @bsb-migration\b/m.test(text) &&
    (/^-- @(?:bsb-block|bsb-tables)\b/m.test(text) || ownedByUs(text))
  );
}

/**
 * Whether `text` explicitly proves it was generated by better-supabase (never
 * inferred from the file path alone).
 */
function isGeneratedContent(relPath: string, text: string): boolean {
  if (isMigrationFile(relPath, text)) {
    return false;
  }

  const ext = extname(relPath).toLowerCase();

  switch (ext) {
    case ".ts":
    case ".mts":
    case ".cts":
    case ".js":
    case ".mjs":
    case ".cjs": {
      return text.startsWith(GENERATED_HEADER) || ownedByUs(text);
    }

    case ".sql": {
      return isGeneratedSql(text);
    }

    case ".json": {
      return isGeneratedJson(text);
    }

    default: {
      return false;
    }
  }
}

/**
 * Returns a skip reason when removing `relPath` with contents `current` is
 * unsafe: migrations, edited scaffolds, modified generated files, and unmanaged
 * files are never auto-deleted.
 */
function keepUnsafeRemoval(
  relPath: string,
  expectedHash?: string,
): (current: string) => string | undefined {
  return (current: string): string | undefined => {
    if (isMigrationFile(relPath, current)) {
      return "migration files are never removed automatically";
    }

    if (sourceFileState(current) === "edited") {
      return "edited scaffold; kept";
    }

    if (relPath.endsWith(".sql") && blockFileState(current) === "edited") {
      return HAND_EDITED;
    }

    if (expectedHash !== undefined && expectedHash !== "") {
      return contentHash(current) === expectedHash
        ? undefined
        : "modified since it was generated; pass --force to remove";
    }

    return isGeneratedContent(relPath, current)
      ? undefined
      : "not generated by better-supabase; pass --force to remove";
  };
}

/** Whether a manifest entry path is a generated `read-sets` SQL block module. */
const isReadSetsSqlModulePath = (path: string): boolean =>
  /(?:^|\/)900_better_supabase_014_read_sets\.sql$/u.test(path) ||
  /(?:^|\/)read-sets\/[^/]+\.sql$/u.test(path);

function parseManifest(parsed: unknown): GenManifest | undefined {
  if (typeof parsed !== "object" || parsed === null || !("version" in parsed)) {
    return undefined;
  }

  if (
    parsed.version === MANIFEST_VERSION &&
    "entries" in parsed &&
    Array.isArray(parsed.entries)
  ) {
    const entries: ManifestEntry[] = [];

    // SAFETY: Array.isArray(parsed.entries) was checked above; widening elements to unknown avoids unsafe any access.
    for (const entry of parsed.entries as readonly unknown[]) {
      if (
        typeof entry === "object" &&
        entry !== null &&
        "path" in entry &&
        typeof entry.path === "string" &&
        "hash" in entry &&
        typeof entry.hash === "string" &&
        "task" in entry &&
        typeof entry.task === "string"
      ) {
        entries.push({ path: entry.path, hash: entry.hash, task: entry.task });
      }
    }

    const hasSqlEntries = entries.some((entry) => entry.task === "sql");

    // Older releases recorded the `read-sets` SQL block file under `types` even
    // when blocks (`sql`) owned it; normalize it to `sql` when `sql` entries
    // exist so `upgrade` and `gen` share one owner without stealing standalone
    // `types`-only read-sets.
    const normalized = hasSqlEntries
      ? entries.map((entry) =>
          entry.task === "types" && isReadSetsSqlModulePath(entry.path)
            ? { ...entry, task: "sql" }
            : entry,
        )
      : entries;

    return { version: MANIFEST_VERSION, entries: normalized };
  }

  if (
    parsed.version === 1 &&
    "files" in parsed &&
    Array.isArray(parsed.files)
  ) {
    const entries: ManifestEntry[] = parsed.files
      .filter((path): path is string => typeof path === "string")
      .map((path) => ({ path, hash: "", task: "types" }));

    return { version: MANIFEST_VERSION, entries };
  }

  return undefined;
}

/**
 * Reads the portable v2 manifest (falling back to a legacy v1 cache manifest if
 * present).
 */
export async function getManifest(root: string): Promise<GenManifest> {
  for (const location of [MANIFEST_FILE, LEGACY_MANIFEST]) {
    const parsed: unknown = await readFile(resolve(root, location), "utf-8")
      .then((text): unknown => JSON.parse(text))
      .catch(() => undefined);

    const manifest = parseManifest(parsed);

    if (manifest !== undefined) {
      return manifest;
    }
  }

  return { version: MANIFEST_VERSION, entries: [] };
}

/**
 * Merges `nextEntries` into `previous`, retaining all entries owned by tasks
 * outside `selectedTasks` so partial runs never drop unselected owners.
 */
function mergeManifest(
  previous: GenManifest,
  nextEntries: readonly ManifestEntry[],
  selectedTasks?: ReadonlySet<string>,
): GenManifest {
  const byPath = new Map<string, ManifestEntry>();

  if (selectedTasks !== undefined) {
    for (const entry of previous.entries) {
      if (!selectedTasks.has(entry.task)) {
        byPath.set(entry.path, entry);
      }
    }
  }

  for (const entry of nextEntries) {
    byPath.set(entry.path, entry);
  }

  const entries = [...byPath.values()].toSorted((a, b) =>
    byCodePoint(a.path, b.path),
  );

  return { version: MANIFEST_VERSION, entries };
}

async function walkFolder(
  dir: string,
  found: string[],
  visited: Set<string>,
  excludeDirs: readonly string[],
): Promise<void> {
  const resolved = resolve(dir);

  if (
    visited.has(resolved) ||
    !existsSync(resolved) ||
    excludeDirs.some(
      (excluded) => resolved === excluded || isInsideAny(resolved, [excluded]),
    )
  ) {
    return;
  }

  visited.add(resolved);

  const entries = await readdir(resolved, { withFileTypes: true }).catch(
    () => [],
  );

  await Promise.all(
    entries.map(async (entry) => {
      const fullPath = resolve(resolved, entry.name);

      if (entry.isDirectory()) {
        if (!SKIP_DIRS.has(entry.name)) {
          await walkFolder(fullPath, found, visited, excludeDirs);
        }

        return;
      }

      if (
        entry.isFile() &&
        SCAN_EXTENSIONS.has(extname(entry.name).toLowerCase())
      ) {
        found.push(fullPath);
      }
    }),
  );
}

/**
 * Scans current output trees, retired subfolders, shared monorepo roots and
 * isolated `--out` trees for generated `.ts`/`.js`/`.json`/`.sql` files not
 * produced by this run. Never includes migrations, edited scaffolds or
 * unmanaged files.
 */
async function scanGeneratedLeftovers(
  root: string,
  current: ReadonlySet<string>,
  allowedRoots: readonly string[],
  scanRoots: readonly string[],
  excludeDirs: readonly string[],
  selectedTasks: ReadonlySet<string> | undefined,
  unselectedPaths: ReadonlySet<string>,
): Promise<readonly string[]> {
  const resolvedRoot = resolve(root);
  const rootsToWalk = new Set<string>(scanRoots.map((dir) => resolve(dir)));

  for (const path of current) {
    const abs = resolve(root, path);

    if (isInsideAny(abs, allowedRoots)) {
      const parent = resolve(root, posix.dirname(path));

      if (parent !== resolvedRoot) {
        rootsToWalk.add(parent);
      }
    }
  }

  const candidates: string[] = [];
  const visited = new Set<string>();

  for (const dir of rootsToWalk) {
    await walkFolder(dir, candidates, visited, excludeDirs);
  }

  const includeBlockSql =
    selectedTasks === undefined || selectedTasks.has("sql");

  const found = await Promise.all(
    candidates.map(async (absPath) => {
      if (!isInsideAny(absPath, allowedRoots)) {
        return [];
      }

      const rel = manifestPath(root, absPath);

      if (
        current.has(rel) ||
        unselectedPaths.has(rel) ||
        isMigrationFile(rel)
      ) {
        return [];
      }

      const text = await readFile(absPath, "utf-8").catch(() => undefined);

      if (text === undefined || !isGeneratedContent(rel, text)) {
        return [];
      }

      if (
        !includeBlockSql &&
        rel.endsWith(".sql") &&
        /^-- @(?:bsb-block|bsb-tables)\b/m.test(text)
      ) {
        return [];
      }

      const keepReason = keepUnsafeRemoval(rel)(text);

      return keepReason === undefined ? [rel] : [];
    }),
  );

  return found.flat();
}

/**
 * Builds guarded `Removal` entries for files this run no longer generates:
 * tracked manifest entries for selected tasks (never unselected owners in
 * partial runs), plus clean-checkout scanned generated files across `.ts`,
 * `.js`, `.json`, `.sql`, retired folders, shared monorepo roots and isolated
 * `--out` trees.
 */
export async function leftoverRemovals(
  root: string,
  generated: readonly string[],
  options: LeftoverOptions = {},
): Promise<Removal[]> {
  const current = new Set(generated);

  const allowedRoots = (options.allowedRoots ?? [root]).map((dir) =>
    resolve(dir),
  );

  const manifest =
    options.isolated === true
      ? { version: MANIFEST_VERSION, entries: [] }
      : await getManifest(root);

  const byPath = new Map<string, string | undefined>();
  const ownerByPath = new Map<string, string>();
  const unselectedPaths = new Set<string>();
  const manifestScanDirs: string[] = [];

  for (const entry of manifest.entries) {
    if (
      options.selectedTasks !== undefined &&
      !options.selectedTasks.has(entry.task)
    ) {
      unselectedPaths.add(entry.path);
      continue;
    }

    if (current.has(entry.path) || isMigrationFile(entry.path)) {
      continue;
    }

    const abs = resolve(root, entry.path);

    if (!isInsideAny(abs, allowedRoots)) {
      continue;
    }

    const parent = resolve(root, posix.dirname(entry.path));

    if (parent !== resolve(root)) {
      manifestScanDirs.push(parent);
    }

    if (existsSync(abs)) {
      byPath.set(entry.path, entry.hash);
      ownerByPath.set(entry.path, entry.task);
    }
  }

  const excludeDirs = (options.excludeDirs ?? []).map((dir) => resolve(dir));

  const scanned =
    options.scan === false
      ? []
      : await scanGeneratedLeftovers(
          root,
          current,
          allowedRoots,
          [...(options.scanRoots ?? []), ...manifestScanDirs],
          excludeDirs,
          options.selectedTasks,
          unselectedPaths,
        );

  for (const rel of scanned) {
    if (!byPath.has(rel)) {
      byPath.set(rel, undefined);
    }
  }

  return [...byPath.entries()]
    .toSorted(([a], [b]) => byCodePoint(a, b))
    .map(([path, expectedHash]) => {
      const owner = ownerByPath.get(path);

      return {
        path,
        keep: keepUnsafeRemoval(path, expectedHash),
        ...(owner === undefined ? {} : { owner }),
      };
    });
}

/**
 * Paths this run no longer generates that are eligible for removal (excluding
 * migrations, edited scaffolds, modified files, unmanaged files and unselected
 * partial-run owners).
 */
export async function leftoverFiles(
  root: string,
  generated: readonly string[],
  options: LeftoverOptions = {},
): Promise<string[]> {
  const removals = await leftoverRemovals(root, generated, options);
  const removable: string[] = [];

  for (const entry of removals) {
    const item = typeof entry === "string" ? { path: entry } : entry;

    const text = await readFile(resolve(root, item.path), "utf-8").catch(
      () => undefined,
    );

    if (text === undefined) {
      continue;
    }

    if (item.keep?.(text) === undefined) {
      removable.push(item.path);
    }
  }

  return removable;
}

/**
 * Path-to-task map for manifest entries owned by tasks outside `selectedTasks`,
 * passed to `FilePlan.owners` so preflight catches cross-task overwrites.
 */
export async function unselectedOwners(
  root: string,
  selectedTasks: ReadonlySet<string>,
): Promise<ReadonlyMap<string, string>> {
  const previous = await getManifest(root);
  const owners = new Map<string, string>();

  for (const entry of previous.entries) {
    if (!selectedTasks.has(entry.task)) {
      owners.set(entry.path, entry.task);
    }
  }

  return owners;
}

/**
 * Renders the portable v2 manifest JSON, merging with previous unselected
 * owners when `selectedTasks` is given.
 */
async function renderManifest(
  root: string,
  files: readonly ManifestEntry[] | readonly string[],
  selectedTasks?: ReadonlySet<string>,
): Promise<string> {
  const entries: readonly ManifestEntry[] = files.map((item) =>
    typeof item === "string" ? { path: item, hash: "", task: "types" } : item,
  );

  const previous: GenManifest =
    selectedTasks === undefined
      ? { version: MANIFEST_VERSION, entries: [] }
      : await getManifest(root);

  const next = mergeManifest(previous, entries, selectedTasks);

  return `${JSON.stringify(next, null, 2)}\n`;
}

/**
 * Builds the `PlannedFile` for `.better-supabase/gen-manifest.json` so the
 * ownership manifest commits atomically inside the same `FilePlan` as every
 * generated artifact and rolls back on write or removal failures.
 */
export async function buildManifestFile(
  root: string,
  files: readonly ManifestEntry[] | readonly string[],
  selectedTasks?: ReadonlySet<string>,
): Promise<PlannedFile> {
  const contents = await renderManifest(root, files, selectedTasks);

  return {
    path: resolve(root, MANIFEST_FILE),
    contents,
    policy: "generated",
    owner: "manifest",
    internal: true,
  };
}

/**
 * Writes the portable v2 manifest outside local caches, merging with previous
 * unselected owners when `selectedTasks` is given. Surfaces write errors.
 */
export async function writeManifest(
  root: string,
  files: readonly ManifestEntry[] | readonly string[],
  selectedTasks?: ReadonlySet<string>,
): Promise<void> {
  const contents = await renderManifest(root, files, selectedTasks);

  await writeAtomic(resolve(root, MANIFEST_FILE), contents);
}
