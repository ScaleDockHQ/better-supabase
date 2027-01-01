import type { ResolvedConfig } from "../../config/index.ts";
import type { StorageScope } from "../contract/storage.ts";

import { resolveBlock } from "../../sql/index.ts";

/** Where blocks install unless their config names another schema. */
export const BLOCK_SCHEMA = "better_supabase";

/**
 * The block API schemas (`blocks.<module>.api`, which `sql.api` fills in) that
 * `config.schemas` doesn't list, sorted. Introspection and typegen read them
 * too, so `database.types.ts` types `client.schema("api").rpc(...)`.
 * `gen.api.types: false` returns none.
 */
export function apiTypeSchemas(
  config: Pick<ResolvedConfig, "blocks" | "gen" | "schemas">,
): readonly string[] {
  if (config.gen.api?.types === false) {
    return [];
  }

  const found = new Set<string>();

  for (const block of Object.values(config.blocks)) {
    const { api } = resolveBlock(block);

    if (api !== undefined) {
      found.add(api.schema);
    }
  }

  return [...found]
    .filter((schema) => !config.schemas.includes(schema))
    .toSorted();
}

/**
 * What the contract's storage hash covers: the schemas `gen` types, object by
 * object, and the block schema as one entry when the config installs blocks.
 * Any other schema a snapshot holds was read for doctor alone.
 */
export function contractScope(
  config: Pick<ResolvedConfig, "blockNames" | "blocks" | "gen" | "schemas">,
): StorageScope {
  const schemas = [...config.schemas, ...apiTypeSchemas(config)];

  return {
    schemas,
    whole:
      config.blockNames.length > 0 && !schemas.includes(BLOCK_SCHEMA)
        ? [BLOCK_SCHEMA]
        : [],
  };
}
