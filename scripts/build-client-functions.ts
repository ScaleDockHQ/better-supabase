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

import { BLOCK_MANIFESTS } from "../packages/better-supabase/src/blocks/registry.ts";
import { SQL_MODULES } from "../packages/better-supabase/src/sql/registry.ts";
import { schemaFileWith } from "../packages/better-supabase/tests/fixtures/schema-file-with.ts";

const ROOT = join(import.meta.dirname, "..");
const SRC_DIR = join(ROOT, "packages/better-supabase/src");
const BLOCKS_DIR = join(SRC_DIR, "blocks");
const OUTPUT = join(SRC_DIR, "sql/client-functions.generated.ts");
const ARGS_OUTPUT = join(SRC_DIR, "sql/block-function-args.generated.ts");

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

const JSON_TYPE = "BlockJson";

const SCALARS = new Map([
  ["bigint", "string | number"],
  ["boolean", "boolean"],
  ["double precision", "number"],
  ["integer", "number"],
  ["numeric", "string | number"],
  ["real", "number"],
  ["smallint", "number"],
]);

const wireType = (sql: string): string => {
  if (sql.endsWith("[]")) {
    return `(${wireType(sql.slice(0, -2))})[]`;
  }

  if (sql === "jsonb" || sql === "json" || sql.includes(".")) {
    return JSON_TYPE;
  }

  return SCALARS.get(sql) ?? "string";
};

const splitParams = (list: string): string[] => {
  const parts: string[] = [];
  let depth = 0;
  let quoted = false;
  let current = "";

  for (const char of list) {
    if (char === "'") {
      quoted = !quoted;
    } else if (!quoted && char === "(") {
      depth += 1;
    } else if (!quoted && char === ")") {
      depth -= 1;
    } else if (!quoted && depth === 0 && char === ",") {
      parts.push(current);
      current = "";
      continue;
    }

    current += char;
  }

  return [...parts, current].map((part) => part.trim()).filter(Boolean);
};

const signatureEnd = (file: string, start: number): number => {
  let depth = 1;
  let quoted = false;

  for (let index = start; index < file.length; index += 1) {
    const char = file[index];

    if (char === "'") {
      quoted = !quoted;
    } else if (!quoted && char === "(") {
      depth += 1;
    } else if (!quoted && char === ")") {
      depth -= 1;

      if (depth === 0) {
        return index;
      }
    }
  }

  return file.length;
};

const paramType = (param: string): string => {
  const match =
    /^"?([a-z_][a-z0-9_]*)"?\s+([\s\S]+?)(\s+default\s+[\s\S]*)?$/i.exec(
      param.replaceAll(/\s+/g, " "),
    );

  if (!match) {
    throw new Error(`build-client-functions: can't read parameter ${param}`);
  }

  const [, name, type, fallback] = match;
  const wire = wireType(type!.toLowerCase());
  const value = wire === JSON_TYPE ? wire : `${wire} | null`;

  return `readonly ${name}${fallback === undefined ? "" : "?"}: ${value}`;
};

/** Each client function's arguments in wire form, read from its api wrapper. */
export function clientFunctionArgs(): Record<string, string> {
  const calls = clientCalls();
  const signatures = new Map<string, Set<string>>();

  for (const [module, names] of Object.entries(calls)) {
    const file = schemaFileWith(module, "api");
    const wanted = new Set(names);

    for (const match of file.matchAll(
      /create or replace function "api"\."([a-z_0-9]+)"\(/g,
    )) {
      const name = match[1]!;

      if (!wanted.has(name)) {
        continue;
      }

      const start = match.index + match[0].length;
      const params = splitParams(file.slice(start, signatureEnd(file, start)));

      const signature =
        params.length === 0 ? "{}" : `{ ${params.map(paramType).join("; ")} }`;

      signatures.set(
        name,
        (signatures.get(name) ?? new Set<string>()).add(signature),
      );
    }
  }

  return Object.fromEntries(
    [...signatures]
      .toSorted(([a], [b]) => a.localeCompare(b))
      .map(([name, set]) => [name, [...set].toSorted().join(" | ")]),
  );
}

/** The contents of `block-function-args.generated.ts`. */
export const renderClientFunctionArgs = (): string => {
  const entries = Object.entries(clientFunctionArgs())
    .map(([name, args]) => `  readonly ${name}: ${args};`)
    .join("\n");

  return `// Generated by scripts/build-client-functions.ts (pnpm client-functions). Do not edit.
/** A JSON value as a block sends it in a \`jsonb\` argument. */
export type ${JSON_TYPE} =
  | string
  | number
  | boolean
  | null
  | { [key: string]: ${JSON_TYPE} | undefined }
  | ${JSON_TYPE}[];

/**
 * The arguments each block function a TypeScript client calls takes, in the
 * wire form a \`BlockTransport\` sends, by function name. Read from the
 * function's SQL signature, so they are part of the public SQL surface.
 */
export interface BlockFunctionArguments {
${entries}
}

/** The name of a block function a TypeScript client calls. */
export type BlockFunctionName = keyof BlockFunctionArguments;
`;
};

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

  const nextArgs = renderClientFunctionArgs();

  if (argv.includes("--check")) {
    const current = existsSync(OUTPUT) ? readFileSync(OUTPUT, "utf-8") : "";

    const currentArgs = existsSync(ARGS_OUTPUT)
      ? readFileSync(ARGS_OUTPUT, "utf-8")
      : "";

    if (current !== next || currentArgs !== nextArgs) {
      console.error(
        "build-client-functions: src/sql/client-functions.generated.ts or src/sql/block-function-args.generated.ts is stale; run `pnpm client-functions`.",
      );
      exit(1);
    }

    console.log(
      "build-client-functions: client-functions.generated.ts and block-function-args.generated.ts are current.",
    );
  } else {
    writeFileSync(OUTPUT, next);
    writeFileSync(ARGS_OUTPUT, nextArgs);
    console.log(
      "build-client-functions: wrote client-functions.generated.ts and block-function-args.generated.ts.",
    );
  }
}
