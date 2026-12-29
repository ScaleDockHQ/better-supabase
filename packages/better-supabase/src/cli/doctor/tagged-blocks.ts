import type { ResolvedConfig } from "../../config/index.ts";
import type { MappingTags } from "../mapping-tags.ts";

import { withMappingTags } from "../mapping-tags.ts";

/**
 * The `@bsb block-table` and `@bsb column` tags (ADR 1190) of the project a
 * resolved config belongs to, which `doctor` reads once before the rules run.
 */
const tagsByConfig = new WeakMap<ResolvedConfig, MappingTags>();

/** Records the app's mapping tags for the rules that read `config`. */
export function recordMappingTags(
  config: ResolvedConfig,
  tags: MappingTags,
): void {
  tagsByConfig.set(config, tags);
}

/**
 * `config.blocks` with the `tables` and `columns` entries the app's mapping
 * tags give, as the render reads them. Config entries win over a tag.
 */
export function taggedBlocks(context: {
  readonly config: ResolvedConfig;
}): ResolvedConfig["blocks"] {
  const tags = tagsByConfig.get(context.config);

  return tags === undefined
    ? context.config.blocks
    : withMappingTags(context.config.blocks, context.config.instances, tags)
        .modules;
}
