import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { moduleContext, registeredModule } from "../module-context.ts";
import { renderSeedUmbrella, seedFunctionName } from "../seeds.ts";
import { schemaPreamble } from "../shared.ts";

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  const functions = ctx.installedModules.flatMap((name) => {
    const module = registeredModule(name);
    const other = moduleContext(name, layout, ctx.installedModules);
    const tables = module?.seeds?.defaults?.(other) ?? [];

    // A module whose defaults render no rows writes no function to call.
    return tables.length === 0
      ? []
      : [{ module: name, fn: other.fn(seedFunctionName(name)) }];
  });

  // Seeded rows can sit in the past, before the metrics' stored points.
  const metrics = ctx.installedModules.includes("metrics")
    ? moduleContext("metrics", layout, ctx.installedModules)
    : undefined;

  const after =
    metrics === undefined || metrics.mode === "custom"
      ? []
      : [
          `  perform ${metrics.fn("metrics_backfill")}(null, p_tenant, now(), null);`,
        ];

  return `${schemaPreamble(ctx)}
${renderSeedUmbrella(ctx.schema, ctx.idType, functions, layout.seedDefaults, after)}`;
}

export const SEEDS: BlockSqlDefinition = {
  name: "seeds",
  version: 1,
  names: { tables: {} },
  title: "Seeds",
  description:
    "seed_tenant_defaults(tenant, variants, locale) applies the defaults every installed block declares, in install order, then backfills the metrics for the organization when the metrics block is installed. The organizations block calls it when an organization is created.",
  requires: [],
  target: "schema",
  build,
};
