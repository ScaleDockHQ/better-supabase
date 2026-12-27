import { readdir, readFile } from "node:fs/promises";
import { join, resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";

import { byCodePoint } from "../compare.ts";
import { schemasDirOf } from "../sql-layout.ts";

/**
 * The block that owns each object of the block schema, by `relation
 * better_supabase.notes` or `function better_supabase.search`.
 */
export type BlockOwners = ReadonlyMap<string, string>;

const MARKER =
  /^-- @bsb-block ([a-zA-Z0-9-]+)@\d+(?: [a-z]+(?: ([a-z0-9-]+))?)?$/m;

const CREATED =
  /^\s*create\s+(?:or\s+replace\s+)?(?:unlogged\s+)?(?<kind>table|materialized\s+view|view|function|type)\s+(?:if\s+not\s+exists\s+)?"?(?<schema>[a-z_]\w*)"?\."?(?<name>[a-z_]\w*)"?/gim;

/** How `blockOwners` keys an object of `kind`. */
export const ownerKey = (kind: string, name: string): string =>
  `${kind === "function" ? "function" : kind === "enum" || kind === "type" ? "type" : "relation"} ${name}`;

/**
 * Reads which block creates what from the block SQL files. The first file wins
 * for an object two files name.
 */
export function blockOwners(files: readonly string[]): BlockOwners {
  const owners = new Map<string, string>();

  for (const text of files) {
    const marker = MARKER.exec(text);
    const block = marker?.[2] ?? marker?.[1];

    if (block === undefined) {
      continue;
    }

    for (const { groups } of text.matchAll(CREATED)) {
      const kind = groups?.["kind"]?.toLowerCase() ?? "";

      const key = ownerKey(
        kind,
        `${groups?.["schema"] ?? ""}.${groups?.["name"] ?? ""}`,
      );

      if (!owners.has(key)) {
        owners.set(key, block);
      }
    }
  }

  return owners;
}

/**
 * `blockOwners` over the project's schema folder. Empty when the project keeps
 * its blocks in migrations, where the whole block schema stays one entry.
 */
export async function getBlockOwners(
  config: ResolvedConfig,
): Promise<BlockOwners> {
  if (config.blockNames.length === 0) {
    return new Map();
  }

  const dir = resolve(config.root, await schemasDirOf(config));
  const names = await readdir(dir, { recursive: true }).catch(() => []);

  return blockOwners(
    await Promise.all(
      names
        .filter((name) => name.endsWith(".sql"))
        .toSorted(byCodePoint)
        .map(async (name) => readFile(join(dir, name), "utf-8")),
    ),
  );
}
