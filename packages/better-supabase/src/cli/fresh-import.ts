import { AsyncLocalStorage } from "node:async_hooks";
import { realpathSync } from "node:fs";
import { createRequire, registerHooks } from "node:module";
import { dirname, extname, join, resolve } from "node:path";
import { env } from "node:process";
import { fileURLToPath, pathToFileURL } from "node:url";

const RUN = "better-supabase-run";
const NATIVE_IMPORT_SPECIFIER = "better-supabase:native-import";
const NATIVE_IMPORT_URL = "file:///better-supabase-native-import.cjs";

function canonicalPath(path: string): string {
  const abs = resolve(path);
  const tail: string[] = [];
  let cursor = abs;

  for (;;) {
    try {
      const real = realpathSync(cursor);

      return tail.length === 0 ? real : join(real, ...tail.toReversed());
    } catch {
      const parent = dirname(cursor);

      if (parent === cursor) {
        return abs;
      }

      tail.push(
        cursor.slice(parent.endsWith("/") ? parent.length : parent.length + 1),
      );
      cursor = parent;
    }
  }
}

const nativeRequire = createRequire(import.meta.url);

const STAGED_EXTENSIONS = [
  "",
  ".ts",
  ".mts",
  ".cts",
  ".js",
  ".mjs",
  ".cjs",
  ".json",
  "/index.ts",
  "/index.js",
] as const;

interface StagedOverlay {
  readonly epoch: number;
  readonly files: ReadonlyMap<string, string>;
}

const stagedStorage = new AsyncLocalStorage<StagedOverlay>();

let hooksInstalled = false;
let runs = 0;
let epochs = 0;

function stripQuery(url: string): string {
  const parsed = new URL(url);
  parsed.search = "";
  parsed.hash = "";

  return fileURLToPath(parsed);
}

function formatFor(path: string): string {
  switch (extname(path).toLowerCase()) {
    case ".ts":
    case ".mts": {
      return "module-typescript";
    }

    case ".cts": {
      return "commonjs-typescript";
    }

    case ".cjs": {
      return "commonjs";
    }

    case ".json": {
      return "json";
    }

    default: {
      return "module";
    }
  }
}

function resolveStagedPath(
  specifier: string,
  parentURL: string | undefined,
  files: ReadonlyMap<string, string>,
): string | undefined {
  let base: string | undefined;

  if (specifier.startsWith("file:")) {
    base = canonicalPath(stripQuery(specifier));
  } else if (specifier.startsWith("/")) {
    base = canonicalPath(specifier);
  } else if (
    (specifier.startsWith("./") || specifier.startsWith("../")) &&
    parentURL?.startsWith("file:") === true
  ) {
    base = canonicalPath(resolve(dirname(stripQuery(parentURL)), specifier));
  }

  if (base === undefined) {
    return undefined;
  }

  const candidates = [
    ...STAGED_EXTENSIONS.map((ext) => `${base}${ext}`),
    ...(base.endsWith(".js") ? [`${base.slice(0, -3)}.ts`] : []),
  ];

  for (const candidate of candidates) {
    if (files.has(candidate)) {
      return candidate;
    }
  }

  return undefined;
}

/**
 * Tags every file a fresh import reaches outside `node_modules` with the
 * entry's run, so Node loads them again too, and serves staged files from the
 * active `withStagedFiles` overlay without requiring them on disk.
 */
function ensureHooks(): void {
  if (hooksInstalled) {
    return;
  }

  hooksInstalled = true;

  registerHooks({
    resolve(specifier, context, next) {
      if (specifier === NATIVE_IMPORT_SPECIFIER) {
        return { url: NATIVE_IMPORT_URL, shortCircuit: true };
      }

      const parent = context.parentURL;
      const overlay = stagedStorage.getStore();

      if (overlay !== undefined) {
        const stagedPath = resolveStagedPath(specifier, parent, overlay.files);

        if (stagedPath !== undefined) {
          const url = pathToFileURL(stagedPath);

          const parentRun =
            parent?.startsWith("file:") === true
              ? new URL(parent).searchParams.get(RUN)
              : null;

          url.searchParams.set(RUN, parentRun ?? `staged-${overlay.epoch}`);

          return { url: url.href, shortCircuit: true };
        }
      }

      const resolved = next(specifier, context);

      if (
        !resolved.url.startsWith("file:") ||
        resolved.url.includes("/node_modules/")
      ) {
        return resolved;
      }

      const run =
        parent?.startsWith("file:") === true
          ? new URL(parent).searchParams.get(RUN)
          : null;

      const tag =
        run ?? (overlay === undefined ? null : `staged-${overlay.epoch}`);

      if (tag === null) {
        return resolved;
      }

      const url = new URL(resolved.url);
      url.searchParams.set(RUN, tag);

      return { ...resolved, url: url.href };
    },
    load(url, context, next) {
      if (url === NATIVE_IMPORT_URL) {
        return {
          format: "commonjs",
          source: "module.exports = (u) => import(u);",
          shortCircuit: true,
        };
      }

      const overlay = stagedStorage.getStore();

      if (overlay !== undefined && url.startsWith("file:")) {
        const path = canonicalPath(stripQuery(url));
        const contents = overlay.files.get(path);

        if (contents !== undefined) {
          return {
            format: formatFor(path),
            source: contents,
            shortCircuit: true,
          };
        }
      }

      return next(url, context);
    },
  });
}

/**
 * Runs `fn` with `files` (absolute paths to contents) exposed to `importFresh`
 * and `getStagedFile`, merged on top of any enclosing staged overlay.
 */
export function withStagedFiles<T>(
  files: ReadonlyMap<string, string>,
  fn: () => Promise<T>,
): Promise<T> {
  if (files.size === 0) {
    return fn();
  }

  ensureHooks();
  const parent = stagedStorage.getStore();
  const merged = new Map<string, string>(parent?.files);

  for (const [path, contents] of files) {
    const abs = resolve(path);
    const canon = canonicalPath(abs);
    merged.set(abs, contents);
    merged.set(canon, contents);
  }

  epochs += 1;

  return stagedStorage.run({ epoch: epochs, files: merged }, fn);
}

/** Reads `path` from the active staged overlay, or `undefined` if not staged. */
export function getStagedFile(path: string): string | undefined {
  const files = stagedStorage.getStore()?.files;

  if (files === undefined) {
    return undefined;
  }

  return files.get(resolve(path)) ?? files.get(canonicalPath(path));
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function unwrapNamespace(
  mod: Record<string, unknown>,
): Record<string, unknown> {
  const cjs = mod["module.exports"];

  return isRecord(cjs) ? { ...cjs, ...mod } : mod;
}

/**
 * Imports a project module and the project files it imports as they are on disk
 * (or in the active `withStagedFiles` overlay), so watch loops and staged
 * dry-run/check passes see edits to a module's dependencies.
 */
export async function importFresh(
  path: string,
): Promise<Record<string, unknown>> {
  ensureHooks();
  runs += 1;
  const target = canonicalPath(path);

  const url = pathToFileURL(target);
  url.searchParams.set(RUN, String(runs));

  // Vitest rewrites literal import() to Vite's module runner, which bypasses
  // Node's registerHooks. Route through Node's own dynamic import() via a
  // virtual CJS helper served by registerHooks so both cache-busting query
  // params and staged overlays work under Vitest.
  if (env["VITEST"] !== undefined && stagedStorage.getStore() !== undefined) {
    // SAFETY: the virtual module exports `(url: string) => Promise<Record<string, unknown>>`.
    const nativeImport = nativeRequire(NATIVE_IMPORT_SPECIFIER) as (
      href: string,
    ) => Promise<Record<string, unknown>>;

    return unwrapNamespace(await nativeImport(url.href));
  }

  // SAFETY: an ES module namespace is an object of its exports.
  return unwrapNamespace((await import(url.href)) as Record<string, unknown>);
}
