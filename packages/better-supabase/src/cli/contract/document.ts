import { posix } from "node:path";

import type { GeneratedFile } from "../../config/index.ts";
import type { Contract, SchemaMeta } from "../../index.ts";
import type { ContractStorage } from "./storage.ts";

import { canonicalJson } from "../../core/canonical-json.ts";
import { GENERATED_HEADER } from "../gen/emit.ts";
import { q } from "../gen/shared.ts";
import { sha256 } from "./storage.ts";

const CONTRACT_SCHEMA_URL =
  "https://unpkg.com/better-supabase/schemas/contract-v1.json";

/** `contract.objects.json`: a short hash per database object, for diagnosis. */
export interface ContractObjects {
  readonly version: 1;
  /** The `storage` hash of the contract these belong to. */
  readonly storage: string;
  readonly objects: ContractStorage["objects"];
}

/** The hash of a contract's content, whatever its key order or layout. */
export const contractHash = (
  contract: Pick<Contract, "storage" | "schema">,
): string =>
  `sha256:${sha256(canonicalJson({ storage: contract.storage, schema: contract.schema }))}`;

/** The contract for `meta`, read from a database with `storage`. */
export function buildContract(
  meta: SchemaMeta,
  storage: ContractStorage,
): Contract {
  const content = { storage: storage.hash, schema: meta };

  return { version: 1, hash: contractHash(content), ...content };
}

export interface ContractPaths {
  readonly json: string;
  readonly js: string;
  readonly dts: string;
  readonly objects: string;
}

/**
 * Where the contract of a generated module goes: `contract.*` beside
 * `generated.ts`, and `<name>.contract.*` beside any other `gen.file`, so two
 * modules in one folder keep a contract each.
 */
export function contractPaths(output: string): ContractPaths {
  const stem = output.replace(/\.[cm]?[jt]sx?$/, "");
  const name = posix.basename(stem);

  const base = posix.join(
    posix.dirname(stem),
    name === "generated" ? "contract" : `${name}.contract`,
  );

  return {
    json: `${base}.json`,
    js: `${base}.js`,
    dts: `${base}.d.ts`,
    objects: `${base}.objects.json`,
  };
}

const isObject = (value: unknown): value is Readonly<Record<string, unknown>> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/**
 * JSON with one line per table, function or enum, so a schema change diffs per
 * entry and two branches that add a table merge.
 */
function entryLines(value: unknown, depth: number, spread: number): string {
  const pad = "  ".repeat(depth);

  if (depth <= spread && isObject(value)) {
    const lines = Object.entries(value)
      .filter(([, item]) => item !== undefined)
      .map(
        ([key, item]) =>
          `${pad}  ${JSON.stringify(key)}: ${entryLines(item, depth + 1, spread)}`,
      );

    if (lines.length > 0) {
      return `{\n${lines.join(",\n")}\n${pad}}`;
    }
  }

  return JSON.stringify(value);
}

/** `contract.json` as text. */
export const serializeContract = (contract: Contract): string => {
  const { $schema: _ignored, ...rest } = contract;

  return `${entryLines({ $schema: CONTRACT_SCHEMA_URL, ...rest }, 0, 2)}\n`;
};

/**
 * The contract's files. `contract.js` hands the JSON to the app through a
 * declared type, so TypeScript reads one line instead of inferring a literal
 * type from the whole document, and no compiler option is needed.
 */
export function contractFiles(
  contract: Contract,
  storage: ContractStorage,
  output: string,
  runtime: string,
): readonly GeneratedFile[] {
  const paths = contractPaths(output);

  const objects: ContractObjects = {
    version: 1,
    storage: storage.hash,
    objects: storage.objects,
  };

  const header = [
    GENERATED_HEADER,
    "/* oxlint-disable */",
    "/* eslint-disable */",
    "",
  ];

  return [
    { path: paths.json, contents: serializeContract(contract) },
    { path: paths.objects, contents: `${entryLines(objects, 0, 1)}\n` },
    {
      path: paths.js,
      contents: [
        header[0],
        // Deno does not pick up a sibling .d.ts without this pragma.
        `// @ts-self-types="./${posix.basename(paths.dts)}"`,
        ...header.slice(1),
        `import contract from "./${posix.basename(paths.json)}" with { type: "json" };`,
        "",
        "export default contract;",
        "",
      ].join("\n"),
    },
    {
      path: paths.dts,
      contents: [
        ...header,
        `import type { Contract } from ${q(runtime)};`,
        "",
        "declare const contract: Contract;",
        "export default contract;",
        "",
      ].join("\n"),
    },
  ];
}
