import * as v from "valibot";

import type { OfflinePack } from "../../powersync/index.ts";

import { isOfflinePack } from "../../powersync/index.ts";

interface PowerSyncGenInput {
  instances?: string[] | undefined;
  packs?: OfflinePack[] | undefined;
  out?: string | undefined;
  import?: string | undefined;
  children?: { table: string; parent: string; column: string }[] | undefined;
}

/** `gen.powersync`. */
export const powersyncGenSchema: v.GenericSchema<PowerSyncGenInput> =
  v.strictObject({
    instances: v.optional(
      v.pipe(
        v.array(v.string()),
        v.minLength(1, "lists at least one block instance"),
      ),
    ),
    packs: v.optional(
      v.array(
        v.custom<OfflinePack>(
          isOfflinePack,
          "is an offline pack from definePack (apiVersion 1)",
        ),
      ),
    ),
    out: v.optional(v.string()),
    import: v.optional(v.string()),
    children: v.optional(
      v.array(
        v.strictObject({
          table: v.pipe(
            v.string(),
            v.regex(/^[a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*$/, "is schema.table"),
          ),
          parent: v.string(),
          column: v.string(),
        }),
      ),
    ),
  });
