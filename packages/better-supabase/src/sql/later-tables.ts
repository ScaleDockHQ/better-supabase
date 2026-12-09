import type { BlockSqlContext } from "./context.ts";
import type { BlockSqlLayout } from "./module-types.ts";

import { renamedInstances, rendersOwnInstance } from "./instance-names.ts";
import { moduleContext } from "./module-context.ts";

/** The quoted tables of a block instance's context. */
export function tablesOf(ctx: BlockSqlContext): ReadonlySet<string> {
  return new Set(
    Object.keys(ctx.names.tables)
      .filter((key) => ctx.hasTable(key))
      .map((key) => ctx.table(key)),
  );
}

/**
 * The tables of the blocks that render after `module`. They don't exist when
 * that module's file runs, so a policy or trigger that names one belongs in the
 * later block's own file, or calls a plpgsql function that binds late.
 */
export function laterTables(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  module: string,
): ReadonlySet<string> {
  const installed = ctx.installedModules;

  return tablesOfModules(
    ctx,
    layout,
    installed.slice(installed.indexOf(module) + 1),
  );
}

/** The quoted tables the installed blocks create, in any render order. */
export function installedTables(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): ReadonlySet<string> {
  return tablesOfModules(ctx, layout, ctx.installedModules);
}

/**
 * `tablesOfModules` results per layout object, then per installed and asked-for
 * module list. A module that renders asks for the same set several times, and
 * each answer builds a context for every block. Like the view columns, the set
 * is held per layout object: a tracked render hands each call the same proxy,
 * which recorded the reads of the first call, and another render gets another
 * proxy, so a cached render records the same reads as before.
 */
const heldTables = new WeakMap<
  BlockSqlLayout,
  Map<string, ReadonlySet<string>>
>();

function tablesOfModules(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  modules: readonly string[],
): ReadonlySet<string> {
  const installed = ctx.installedModules;
  const key = JSON.stringify([installed, modules]);

  const byLayout =
    heldTables.get(layout) ?? new Map<string, ReadonlySet<string>>();

  const held = byLayout.get(key);

  if (held !== undefined) {
    return held;
  }

  const tables = computeTables(layout, installed, modules);
  byLayout.set(key, tables);
  heldTables.set(layout, byLayout);

  return tables;
}

function computeTables(
  layout: BlockSqlLayout,
  installed: readonly string[],
  modules: readonly string[],
): ReadonlySet<string> {
  return new Set(
    modules
      .flatMap((block) => [
        ...(rendersOwnInstance(block, layout)
          ? [moduleContext(block, layout, installed)]
          : []),
        ...renamedInstances(block, layout).map((instance) =>
          moduleContext(block, layout, installed, instance.name),
        ),
      ])
      .filter((owner) => owner.mode !== "custom")
      .flatMap((owner) => [...tablesOf(owner)]),
  );
}
