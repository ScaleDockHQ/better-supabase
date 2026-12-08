import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { findPackageJSON } from "node:module";

import type { DiskStore } from "./disk-store.ts";

import { VERSION } from "../version.ts";
import { createDiskStore } from "./disk-store.ts";
import { cacheEnabled, cacheRoot } from "./store.ts";

/** Bumped when the stored entry's shape changes. */
const FORMAT = 1;

/**
 * Plans kept: one per target state and file set. A plan with its diagnostics is
 * about 4 MB on a schema of 700 tables.
 */
const KEPT = 4;

/** A `planSchemaFiles` result as the store keeps it. */
export interface StoredPlan {
  /** The plan, written by pg-delta's `serializePlan`. */
  readonly plan: string;
  readonly loadDiagnostics: readonly unknown[];
  readonly targetDiagnostics: readonly unknown[];
  readonly driftDiagnostics: readonly unknown[];
  readonly skipped: readonly { readonly file: string; readonly stmt: string }[];
}

/** The store and the tool versions every key holds. */
export interface PlanCache {
  readonly store: DiskStore;
  /** The pg-delta, pg-topo and Node.js versions (`planToolVersions`). */
  readonly tools: string;
}

/**
 * Keeps plans in `<cache>/plans/plans.json` (ADR 1317), salted with the CLI's
 * salt and the entry format.
 *
 * @param folder - The cache folder.
 * @param salt - The CLI version, or another salt that changes with its build.
 * @returns The store; call `flush` after `set`.
 */
export const createPlanStore = (folder: string, salt: string): DiskStore =>
  createDiskStore({
    folder,
    name: "plans/plans.json",
    salt: `${salt}:plan-${String(FORMAT)}`,
    kept: KEPT,
  });

const versionAt = (manifest: string | undefined): string | undefined => {
  if (manifest === undefined) {
    return undefined;
  }

  const parsed: unknown = JSON.parse(readFileSync(manifest, "utf-8"));

  return typeof parsed === "object" &&
    parsed !== null &&
    "version" in parsed &&
    typeof parsed.version === "string"
    ? parsed.version
    : undefined;
};

/**
 * The installed pg-delta and pg-topo versions and the Node.js version, read
 * from their `package.json` (pg-topo as pg-delta resolves it, its peer). Either
 * package missing returns `undefined`, and the diff plans without the cache.
 */
export function planToolVersions(): string | undefined {
  try {
    const delta = findPackageJSON("@supabase/pg-delta", import.meta.url);
    const deltaVersion = versionAt(delta);

    const topoVersion =
      delta === undefined
        ? undefined
        : versionAt(findPackageJSON("@supabase/pg-topo", delta));

    if (deltaVersion === undefined || topoVersion === undefined) {
      return undefined;
    }

    return `pg-delta@${deltaVersion}:pg-topo@${topoVersion}:node@${process.version}`;
  } catch {
    return undefined;
  }
}

/**
 * The plan cache for the project at `root`, or `undefined` under `--no-cache`
 * or when the tool versions can't be read.
 */
export function openPlanCache(root: string): PlanCache | undefined {
  const tools = cacheEnabled() ? planToolVersions() : undefined;

  return tools === undefined
    ? undefined
    : { store: createPlanStore(cacheRoot(root), VERSION), tools };
}

/** What decides one `planSchemaFiles` result. */
export interface PlanKeyInput {
  /** The files pg-delta loads, in load order. */
  readonly files: readonly { readonly name: string; readonly sql: string }[];
  /** The call's options other than the accepted renames. */
  readonly options: Readonly<Record<string, unknown>>;
  /** The accepted renames, as `from>to` stable ids. */
  readonly accepted: readonly string[];
  readonly tools: string;
  readonly fingerprint: string;
}

/**
 * A SHA-256 over everything that decides a plan. Each part is hashed with its
 * length, so a path and its content can't run together.
 */
export function planKey(input: PlanKeyInput): string {
  const hash = createHash("sha256");

  const part = (text: string): void => {
    hash.update(`${String(Buffer.byteLength(text))}:`);
    hash.update(text);
  };

  part(input.tools);
  part(input.fingerprint);
  part(JSON.stringify(input.options));
  part(JSON.stringify(input.accepted));
  part(String(input.files.length));

  for (const file of input.files) {
    part(file.name);
    part(file.sql);
  }

  return hash.digest("hex");
}

const isDiagnostic = (value: unknown): boolean =>
  typeof value === "object" &&
  value !== null &&
  "code" in value &&
  typeof value.code === "string" &&
  "severity" in value &&
  typeof value.severity === "string" &&
  "message" in value &&
  typeof value.message === "string";

const isSkipped = (value: unknown): boolean =>
  typeof value === "object" &&
  value !== null &&
  "file" in value &&
  typeof value.file === "string" &&
  "stmt" in value &&
  typeof value.stmt === "string";

const listOf = (value: unknown, check: (item: unknown) => boolean): boolean =>
  Array.isArray(value) && value.every((item) => check(item));

/** Whether `value` is an entry the store wrote; a damaged one plans again. */
export function isStoredPlan(value: unknown): value is StoredPlan {
  return (
    typeof value === "object" &&
    value !== null &&
    "plan" in value &&
    typeof value.plan === "string" &&
    "loadDiagnostics" in value &&
    listOf(value.loadDiagnostics, isDiagnostic) &&
    "targetDiagnostics" in value &&
    listOf(value.targetDiagnostics, isDiagnostic) &&
    "driftDiagnostics" in value &&
    listOf(value.driftDiagnostics, isDiagnostic) &&
    "skipped" in value &&
    listOf(value.skipped, isSkipped)
  );
}
