import type { DoctorContext, FindingInput } from "./rules.ts";

import { PRESET_CATALOG } from "../../preset/index.ts";

/** The block that records each kind of link. */
const RECORDED_BY = {
  conversion: "document-links",
  relation: "relations",
} as const;

/**
 * Declared conversion and relation links between installed blocks while the
 * block that records them is missing (BS353). A conversion still runs through
 * the source row's origin columns, but `documentLinks.trace` finds nothing.
 */
export function linksWithoutStore(context: DoctorContext): FindingInput[] {
  const installed = new Set(
    Object.entries(context.config.blocks).map(([instance, entry]) =>
      typeof entry?.block === "string" ? entry.block : instance,
    ),
  );

  return PRESET_CATALOG.blocks
    .filter((block) => installed.has(block.name))
    .flatMap((block) =>
      (block.links ?? []).flatMap((link): FindingInput[] => {
        if (link.kind === "reference" || !installed.has(link.target.block)) {
          return [];
        }

        const store = RECORDED_BY[link.kind];

        return installed.has(store)
          ? []
          : [
              {
                message: `${block.name} declares the ${link.kind} link "${link.key}" to ${link.target.block}, and ${store} is not installed, so the link is not recorded. Run better-supabase add ${store}.`,
                target: `blocks.${block.name}`,
              },
            ];
      }),
    );
}
