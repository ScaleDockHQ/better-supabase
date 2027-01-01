import type { ResolvedConfig } from "../../config/index.ts";

import { renderBlocks, renderKey } from "../../sql/index.ts";
import { configImportsKey } from "../cache/config-imports.ts";
import { generatorHash } from "../sql/generator-hash.ts";
import { layoutFor } from "../sql/providers.ts";
import { VERSION } from "../version.ts";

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
 * Reads which block creates what from the SQL of the blocks. The first file
 * wins for an object two files name.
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

/** The owners this process read, for `gen --watch`. */
const memory = new Map<string, BlockOwners>();

/**
 * `blockOwners` of the blocks the config installs. Rendered from the config and
 * not read from the schema folder, because one `gen` run writes the contract
 * before the block files. Read sets are left out: their files import the client
 * that the same run generates.
 */
export async function getBlockOwners(
  config: ResolvedConfig,
): Promise<BlockOwners> {
  if (config.blockNames.length === 0) {
    return new Map();
  }

  const layout = await layoutFor(config, {}, config.blockNames, false);

  const key = renderKey(
    config.blockNames,
    layout,
    `${VERSION}:${await generatorHash()}:${configImportsKey(config.root)}`,
  );

  const held = key === undefined ? undefined : memory.get(key);

  if (held !== undefined) {
    return held;
  }

  const owners = blockOwners(
    renderBlocks(config.blockNames, layout)
      .filter(({ kind }) => kind === "schema")
      .map(({ contents }) => contents),
  );

  if (key !== undefined) {
    memory.set(key, owners);
  }

  return owners;
}
