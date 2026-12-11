import type { BlockSqlContext } from "./context.ts";
import type {
  BlockSqlLayout,
  BlockSqlDeprecation,
  BlockSql,
} from "./module-types.ts";

import { createModuleContext } from "./context.ts";
import { SQL_FUNCTION_RENAMES } from "./function-renames.ts";
import { moduleContextSource } from "./module-context.ts";
import { blockSqlVersion } from "./module-types.ts";
import { rerunnableDdl } from "./pipeline/static.ts";
import {
  SQL_MODULES,
  checkMigrationOptions,
  checkModules,
} from "./registry.ts";
import { nameMigrationSql } from "./rename-sql.ts";
import { UpgradeFloorError, upgradeFloor } from "./upgrade-floor.ts";

/**
 * The compatibility wrappers of a module's deprecated symbols that are not
 * removed yet.
 */
export function deprecationWrappers(
  module: BlockSql,
  ctx: BlockSqlContext,
): string {
  return (module.deprecated ?? [])
    .flatMap((entry) =>
      entry.removed === undefined && entry.wrapper
        ? [
            `\n-- Deprecated since ${entry.since}: use ${entry.use}.\n${entry.wrapper(ctx).trim()}\n`,
          ]
        : [],
    )
    .join("");
}

/**
 * An installed module, from its file's `@bsb-block` line or the
 * `better_supabase.blocks` table.
 */
export interface InstalledBlock {
  /** The instance: the module's name, or the key of a renamed instance. */
  readonly module: string;
  /** The module, when the instance installs it under another name. */
  readonly block?: string;
  readonly version: number;
}

/** What `upgrade` runs for one instance behind the current version. */
export interface BlockSqlUpgradePlan {
  /** The instance. */
  readonly module: string;
  readonly from: number;
  readonly to: number;
  readonly steps: readonly {
    readonly from: number;
    readonly description: string;
    readonly sql: string;
    /**
     * The tables of the app's own (`layout.ownTables`, including the ones a
     * block's `tables` maps onto) that `sql` names, as `schema.table`.
     */
    readonly adopted: readonly string[];
  }[];
}

const escaped = (text: string): string =>
  text.replaceAll(/[$()*+.?[\\\]^{|}]/gu, String.raw`\$&`);

/**
 * The entries of `ownTables` (`schema.table`) that `sql` names, quoted or not.
 * A step reads a mapped table through `ctx.table`, so this is the list of the
 * app's tables the step alters or copies into.
 */
export function adoptedTablesOf(
  sql: string,
  ownTables: Readonly<Record<string, string>> | undefined,
): readonly string[] {
  return Object.keys(ownTables ?? {})
    .filter((key) => {
      const dot = key.indexOf(".");
      const schema = dot === -1 ? "public" : key.slice(0, dot);
      const name = key.slice(dot + 1);

      return (
        sql.includes(`"${schema}"."${name}"`) ||
        new RegExp(
          String.raw`(?<![\w."])${escaped(schema)}\.${escaped(name)}(?![\w"])`,
          "u",
        ).test(sql)
      );
    })
    .toSorted();
}

/**
 * The upgrade steps for modules installed at an older version. A version
 * without a step needs none: the module file upgrades in place. Modules in
 * custom mode belong to the app and are skipped. A module whose table move
 * frees a name another module's move takes comes first. Throws an
 * `UpgradeFloorError` when a module is older than `UPGRADE_FLOOR_RELEASE`,
 * whose steps this release no longer has.
 */
export function upgradePlan(
  installed: readonly InstalledBlock[],
  layout: BlockSqlLayout = {},
  modules: Readonly<Record<string, BlockSql>> = SQL_MODULES,
): BlockSqlUpgradePlan[] {
  checkModules(layout.modules, modules);
  checkMigrationOptions(layout.modules, layout.ownTables);

  const names = [
    ...new Set(installed.map((entry) => entry.block ?? entry.module)),
  ];

  const below: { module: string; version: number; floor: number }[] = [];

  const plans = installed.flatMap((entry): BlockSqlUpgradePlan[] => {
    const block = entry.block ?? entry.module;
    const module = modules[block];

    if (!module) {
      return [];
    }

    const to = blockSqlVersion(module);

    if (entry.version >= to) {
      return [];
    }

    // A step moves data of modules it never renders with, so the render's
    // integrates check stays off.
    const { integrations: _, ...options } = moduleContextSource(
      block,
      layout,
      names,
      entry.module === block ? undefined : entry.module,
    );

    const namesOf = (name: string) => modules[name]?.names;
    const ctx = createModuleContext(block, namesOf, options);

    if (ctx.mode === "custom") {
      return [];
    }

    const floor = upgradeFloor(block);

    if (entry.version < floor) {
      below.push({ module: entry.module, version: entry.version, floor });

      return [];
    }

    const migrations = module.names?.migrations ?? [];

    // A step that runs before a table move reads the table by its old name.
    const contextAt = (from: number): BlockSqlContext => {
      const pending = migrations.filter((move) => move.from > from);

      if (pending.length === 0 || !module.names) {
        return ctx;
      }

      const tables = { ...module.names.tables };

      for (const move of pending) {
        const table = tables[move.table];

        if (table && move.was) {
          tables[move.table] = { ...table, name: move.was };
        }
      }

      const before = { ...module.names, tables };

      return createModuleContext(
        block,
        (name) => (name === block ? before : namesOf(name)),
        options,
      );
    };

    const moves = migrations.map((migration) => ({
      from: migration.from,
      description: migration.description,
      sql: (each: BlockSqlContext) => nameMigrationSql(each, migration),
    }));

    const steps = [...moves, ...(module.upgrades ?? [])]
      .filter((step) => step.from >= entry.version && step.from < to)
      .toSorted((a, b) => a.from - b.from)
      .map((step) => {
        // Upgrade steps run over an installed database, so each statement
        // they repeat is rerunnable.
        const sql = rerunnableDdl(
          step.sql(moves.includes(step) ? ctx : contextAt(step.from)).trim(),
        );

        return {
          from: step.from,
          description: step.description,
          sql,
          adopted: adoptedTablesOf(sql, layout.ownTables),
        };
      });

    return [{ module: entry.module, from: entry.version, to, steps }];
  });

  if (below.length > 0) {
    throw new UpgradeFloorError(below);
  }

  return plans;
}

/** Every deprecated or removed module symbol, with its module. */
export function moduleDeprecations(
  modules: Readonly<Record<string, BlockSql>> = SQL_MODULES,
): readonly (BlockSqlDeprecation & { readonly module: string })[] {
  const renamed = SQL_FUNCTION_RENAMES.filter(([module]) => module in modules);

  return [
    ...Object.values(modules).flatMap((module) =>
      (module.deprecated ?? []).map((entry) => ({
        ...entry,
        module: module.name,
      })),
    ),
    ...renamed.map(([module, from, to]) => ({
      kind: "function" as const,
      symbol: `better_supabase.${from}`,
      use: `better_supabase.${to}`,
      since: "0.88.0",
      removed: "0.88.0",
      module,
    })),
  ];
}
