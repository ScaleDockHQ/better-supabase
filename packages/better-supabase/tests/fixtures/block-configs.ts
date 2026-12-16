import * as fc from "fast-check";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";
import type { BlockSqlFile } from "../../src/sql/module-types.ts";

import { optionSchemaOf } from "../../src/blocks/options-registry.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { ownTablesOf } from "./own-tables.ts";

/** Every SQL module but `pgtap`, which holds the test helpers. */
const NAMES: readonly string[] = Object.keys(SQL_MODULES).filter(
  (name) => name !== "pgtap",
);

/** Modules that refuse a renamed tenant column on a table they create. */
const KEEPS_TENANT: ReadonlySet<string> = new Set([
  "credentials",
  "webhook-inbox",
  "incoming-webhooks",
]);

/**
 * A value for each option kind whose meaning the option's name doesn't carry:
 * flags, small counts and short lists, the empty list included. `string` and
 * `unknown` options name tables, functions or shapes, so they keep their
 * defaults.
 */
const VALUES: Readonly<Record<string, fc.Arbitrary<unknown>>> = {
  boolean: fc.boolean(),
  number: fc.integer({ min: 1, max: 100 }),
  strings: fc.uniqueArray(fc.constantFrom("pending", "on_hold", "review"), {
    maxLength: 2,
  }),
};

/** `blocks.<module>.columns` renaming the tenant column of each table. */
function tenantRenamed(
  module: string,
): Record<string, { readonly tenant: string }> {
  return Object.fromEntries(
    Object.entries(SQL_MODULES[module]?.names?.tables ?? {})
      .filter(([, table]) => "tenant" in table.columns)
      .map(([name]) => [name, { tenant: "org_id" }]),
  );
}

/** One module's entry in `blocks`: options and layout, each part optional. */
function entryOf(module: string): fc.Arbitrary<Record<string, unknown>> {
  const options = Object.entries(optionSchemaOf(module)?.specs ?? {}).flatMap(
    ([key, spec]): [string, fc.Arbitrary<unknown>][] => {
      const value = VALUES[spec.kind];

      return value === undefined ? [] : [[key, value]];
    },
  );

  const renamed = tenantRenamed(module);

  const renames =
    KEEPS_TENANT.has(module) || Object.keys(renamed).length === 0
      ? {}
      : { columns: fc.constant(renamed) };

  return fc.record(
    {
      options: fc.record(Object.fromEntries(options), { requiredKeys: [] }),
      ...renames,
      schema: fc.constant("app_private"),
      api: fc.constantFrom("api", false),
      scope: fc.constantFrom(
        ...(SQL_MODULES[module]?.scopes ?? ["tenant", "user", "none"]),
      ),
      idType: fc.constantFrom("uuid", "text", "bigint", "integer"),
      events: fc.boolean(),
      audit: fc.boolean(),
    },
    { requiredKeys: [] },
  );
}

/** A set of blocks with generated options, and how it is rendered. */
export interface BlockSet {
  readonly names: readonly string[];
  readonly modules: AnyBlocksConfig;
  readonly rerunnable: boolean;
  /** Whether the app's tables stand in for every table they can. */
  readonly overApp: boolean;
}

/**
 * One to three blocks, each with generated options, schema, API schema, scope,
 * id type, events, audit and tenant column, rendered as a rerunnable migration
 * or as schema files, over the block's own tables or the app's.
 */
export const blockSet: fc.Arbitrary<BlockSet> = fc
  .uniqueArray(fc.constantFrom(...NAMES), { minLength: 1, maxLength: 3 })
  .chain((names) =>
    fc.record({
      names: fc.constant(names),
      entries: fc.tuple(...names.map(entryOf)),
      rerunnable: fc.boolean(),
      overApp: fc.boolean(),
    }),
  )
  .map(({ names, entries, rerunnable, overApp }) => ({
    names,
    // SAFETY: each entry holds keys of a block entry with values of their
    // kind; `renderBlocks` refuses the combinations a block does not take.
    modules: Object.fromEntries(
      names.map((name, at) => [name, entries[at]]),
    ) as AnyBlocksConfig,
    rerunnable,
    overApp,
  }));

/**
 * The files `renderBlocks` writes for the set, with the blocks in `order`, or
 * `undefined` when it refuses the options with a `TypeError`, as it does for a
 * combination a block does not take.
 */
export function renderSet(
  set: BlockSet,
  order: readonly string[] = set.names,
): readonly BlockSqlFile[] | undefined {
  try {
    return renderBlocks(order, {
      modules: set.modules,
      rerunnable: set.rerunnable,
      ...(set.overApp
        ? { ownTables: ownTablesOf(set.modules, set.names) }
        : {}),
    });
  } catch (error) {
    if (error instanceof TypeError) {
      return undefined;
    }

    throw error;
  }
}
