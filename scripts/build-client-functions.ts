/**
 * Writes `packages/better-supabase/src/sql/client-functions.generated.ts`: the
 * module functions each TypeScript client calls over a `BlockTransport`, read
 * from the sources the same way `clientCalls()` always did. `pnpm
 * client-functions` writes it and `pnpm client-functions:check` (part of `pnpm
 * verify`) fails when it is stale.
 *
 * The output depends on `packages/better-supabase/src/**` (the client code and
 * the SQL modules that render the `api` wrappers).
 */
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { argv, exit } from "node:process";

import type { BlockConfig } from "../packages/better-supabase/src/config/blocks.ts";

import { BLOCK_MANIFESTS } from "../packages/better-supabase/src/blocks/registry.ts";
import { SQL_MODULES } from "../packages/better-supabase/src/sql/registry.ts";
import { renderBlocks } from "../packages/better-supabase/src/sql/render.ts";

const ROOT = join(import.meta.dirname, "..");
const SRC_DIR = join(ROOT, "packages/better-supabase/src");
const BLOCKS_DIR = join(SRC_DIR, "blocks");
const OUTPUT = join(SRC_DIR, "sql/client-functions.generated.ts");

// list_roles and set_permission_override exist only under the catalog model,
// the approval policy functions only with tenant policies, and the document
// discount functions of promotions only once options.documents names a document type.
const MODULE_OPTIONS: ReadonlyMap<string, BlockConfig> = new Map([
  ["permissions", { model: "catalog" }],
  ["approvals", { options: { tenantPolicies: true } }],
  ["legal-entities", { options: { on: ["invoices"] } }],
  ["profiles", { options: { emailReadPermission: "members.read_emails" } }],
  ["promotions", { options: { documents: ["quote", "invoice"] } }],
]);

// Record access requests exist only next to a subject with a team, project
// costs only next to tasks, supplier statuses from qualifications only next
// to qualifications, drop ship purchase orders only next to inventory, and
// funding's time and invoice functions only next to those blocks, Intrastat
// only next to inventory, and the legal-entities number check only once
// options.on names a document kind.
const MODULE_BLOCKS: ReadonlyMap<string, readonly string[]> = new Map([
  ["access-requests", ["subjects"]],
  ["billable-time", ["tasks"]],
  ["contacts", ["qualifications"]],
  ["funding", ["time-entries", "invoices"]],
  ["orders", ["catalog", "inventory"]],
  ["shipments", ["inventory"]],
  ["legal-entities", ["invoices"]],
  ["promotions", ["quotes", "invoices"]],
]);

const TEAM_SUBJECT = {
  record: { table: "public.records", team: { actions: ["read"] } },
};

/** The schema file, with `billing` for a module that needs its customer column. */
export const schemaFileWith = (
  name: string,
  api: NonNullable<BlockConfig["api"]>,
): string => {
  try {
    const needs = MODULE_BLOCKS.get(name);

    const modules = { [name]: { ...MODULE_OPTIONS.get(name), api } };

    const files = needs
      ? renderBlocks([...needs, name], { modules, subjects: TEAM_SUBJECT })
      : renderBlocks([name], { modules });

    return files.find((file) => file.module === name && file.kind === "schema")!
      .contents;
  } catch {
    return renderBlocks(["billing", name], {
      modules: { [name]: { api } },
    }).find((file) => file.module === name && file.kind === "schema")!.contents;
  }
};

const withoutComments = (source: string): string =>
  source.replaceAll(/\/\*[\s\S]*?\*\//g, "").replaceAll(/^\s*\/\/.*$/gm, "");

const literals = (sources: readonly string[]): Set<string> =>
  new Set(
    sources.flatMap((source) =>
      [...withoutComments(source).matchAll(/"([a-z_][a-z0-9_]*)"/g)].map(
        (match) => match[1]!,
      ),
    ),
  );

const read = (dir: string, files: readonly string[]): string[] =>
  files.map((file) => readFileSync(join(dir, file), "utf-8"));

/**
 * The wrapped functions whose names the TypeScript side spells out: each
 * block's own files for its modules, and the transport code outside the blocks
 * (credentials, streams, the Chat SDK state) for every module.
 */
export function clientCalls(): Record<string, string[]> {
  const shared = literals(
    read(
      SRC_DIR,
      readdirSync(SRC_DIR, { recursive: true, encoding: "utf-8" }).filter(
        (file) =>
          file.endsWith(".ts") &&
          !["blocks", "cli", "sql"].some((dir) => file.startsWith(`${dir}/`)),
      ),
    ).filter((source) =>
      /\bBlock(?:Transport|Call)\b|\bblockCall\(/.test(source),
    ),
  );

  const own = new Map<string, Set<string>>();

  for (const dir of readdirSync(BLOCKS_DIR)) {
    const path = join(BLOCKS_DIR, dir);

    if (!existsSync(join(path, "manifest.ts"))) {
      continue;
    }

    const names = literals(
      read(
        path,
        readdirSync(path).filter((file) => file.endsWith(".ts")),
      ),
    );

    for (const block of BLOCK_MANIFESTS) {
      if (
        readFileSync(join(path, "manifest.ts"), "utf-8").includes(
          `name: "${block.name}"`,
        )
      ) {
        for (const module of block.sql) {
          own.set(module, names);
        }
      }
    }
  }

  const calls: Record<string, string[]> = {};

  for (const module of Object.values(SQL_MODULES)) {
    if (module.target !== "schema") {
      continue;
    }

    const file = schemaFileWith(module.name, "api");
    const names = own.get(module.name) ?? new Set<string>();

    const called = [
      ...new Set(
        [
          ...file.matchAll(
            /create or replace function "api"\."([a-z_0-9]+)"\(/g,
          ),
        ].map((match) => match[1]!),
      ),
    ]
      .filter((name) => names.has(name) || shared.has(name))
      .toSorted();

    if (called.length > 0) {
      calls[module.name] = called;
    }
  }

  return Object.fromEntries(
    Object.entries(calls).toSorted(([a], [b]) => a.localeCompare(b)),
  );
}

/** The contents of `client-functions.generated.ts`. */
export const renderClientFunctions = (): string => {
  const entries = Object.entries(clientCalls())
    .map(
      ([module, names]) =>
        `  ${JSON.stringify(module)}: ${JSON.stringify(names.join(" "))},`,
    )
    .join("\n");

  return `// Generated by scripts/build-client-functions.ts (pnpm client-functions). Do not edit.
/**
 * The module functions each TypeScript client calls over a \`BlockTransport\`, by
 * module, separated by spaces. \`blocks.<module>.api\` always writes their
 * wrappers, also when \`functions\` lists fewer, so \`rpcTransport\` reaches every
 * call the client makes.
 */
export const CLIENT_FUNCTIONS: Readonly<Record<string, string>> = {
${entries}
};
`;
};

if (import.meta.main) {
  const next = renderClientFunctions();

  if (argv.includes("--check")) {
    const current = existsSync(OUTPUT) ? readFileSync(OUTPUT, "utf-8") : "";

    if (current !== next) {
      console.error(
        "build-client-functions: src/sql/client-functions.generated.ts is stale; run `pnpm client-functions`.",
      );
      exit(1);
    }

    console.log(
      "build-client-functions: client-functions.generated.ts is current.",
    );
  } else {
    writeFileSync(OUTPUT, next);
    console.log("build-client-functions: wrote client-functions.generated.ts.");
  }
}
