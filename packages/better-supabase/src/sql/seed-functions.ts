import type { ResolvedConfig } from "../config/index.ts";

import { moduleLayout } from "./layout.ts";
import { moduleContext } from "./module-context.ts";
import { SQL_MODULES } from "./registry.ts";
import { seedFunctionName } from "./seeds.ts";

/** An installed module that declares tenant defaults, and its seed function. */
export interface SeedDefaultsFunction {
  readonly module: string;
  /** The schema-qualified function, as SQL. */
  readonly fn: string;
  readonly variants: readonly string[];
}

/**
 * The `seed_<module>_defaults` functions of the installed modules, in install
 * order.
 */
export function seedDefaultsFunctions(
  config: ResolvedConfig,
): readonly SeedDefaultsFunction[] {
  const layout = moduleLayout(config);

  return config.blockNames.flatMap((name) => {
    const module = SQL_MODULES[name];

    if (module?.seeds?.defaults === undefined) {
      return [];
    }

    return [
      {
        module: name,
        fn: moduleContext(name, layout, config.blockNames).fn(
          seedFunctionName(name),
        ),
        variants: module.seeds.variants ?? [],
      },
    ];
  });
}

/**
 * The installed `metrics_backfill` function as SQL, `undefined` without the
 * metrics block or in its custom mode. Seeding runs it, because seeded rows can
 * sit before the stored points.
 */
export function metricsBackfillFunction(
  config: ResolvedConfig,
): string | undefined {
  if (!config.blockNames.includes("metrics")) {
    return undefined;
  }

  const ctx = moduleContext("metrics", moduleLayout(config), config.blockNames);

  return ctx.mode === "custom" ? undefined : ctx.fn("metrics_backfill");
}
