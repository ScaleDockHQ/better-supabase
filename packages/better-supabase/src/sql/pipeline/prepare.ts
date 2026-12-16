import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlLayout, BlockSql } from "../module-types.ts";

import { applyActorWriteGuards } from "../actor-guard.ts";
import { blockNamesOnAppTables } from "../app-table-names.ts";
import { rangeChecks } from "../emit/check.ts";
import { withIdDefaults } from "../id-default.ts";
import { bodyWithMachines } from "../machines.ts";
import {
  overAppTables,
  overAppViews,
  withoutAppTableEdits,
  withoutCoveredIndexes,
  withoutExposedGrants,
  withoutImpliedUniqueIndexes,
  withoutUnmappedColumns,
  withoutUnmappedTables,
} from "../over-app-tables.ts";
import { withoutAppTablePolicies } from "../policy-cover.ts";
import { renderSeedDefaults, seedFunctionName } from "../seeds.ts";
import { schemaPreamble } from "../shared.ts";
import { subjectColumnsSql } from "../subject-foreign-keys.ts";
import { applyTenantIndexes } from "../tenant-indexes.ts";
import { applyTenantScope } from "../tenant-scope.ts";
import { applyUpdatedAtTriggers } from "../updated-at-triggers.ts";
import { appTableSet } from "./resolve.ts";

/**
 * `sql` with the parameter qualifiers of renamed functions renamed too:
 * PL/pgSQL and SQL functions name a parameter `fn.param`, so
 * `create_organization.name` follows `create_organization` to
 * `create_workspace.name`.
 */
export function renameQualifiers(sql: string, ctx: BlockSqlContext): string {
  let out = sql;

  for (const [from, to] of ctx.functionRenames()) {
    out = out.replaceAll(
      new RegExp(`(?<![\\w."$])${from}\\.(?=[a-z_])`, "g"),
      `${to}.`,
    );
  }

  return out;
}

/**
 * Guards a file's SQL under its header: the marker the CLI recognizes a managed
 * file by stays on the first lines, and the helper functions follow it.
 */
export function guardBelowHeader(
  contents: string,
  layout: BlockSqlLayout,
): string {
  const split = contents.indexOf("\n\n");

  if (split === -1) {
    return applyActorWriteGuards(contents, layout);
  }

  return `${contents.slice(0, split)}\n${applyActorWriteGuards(contents.slice(split + 1), layout)}`;
}

export function moduleSql(
  module: BlockSql,
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string {
  // The tenant indexes run after the actor guards: they only append `create
  // index` statements, and they read the policies the guards already masked.
  // The shared updated_at triggers come last and only append triggers.
  // The typed subject columns come after the table's own statements, which
  // they alter.
  const sql = `${applyUpdatedAtTriggers(
    applyTenantIndexes(
      applyActorWriteGuards(
        applyTenantScope(
          rangeChecks(
            `${inOwnSchema(bodyWithMachines(module, ctx, layout), ctx)}${seedDefaultsSql(module, ctx)}`,
          ),
          ctx,
        ),
        layout,
      ),
      ctx,
    ),
    ctx,
  )}${subjectColumnsSql(ctx)}`;

  return withIdDefaults(sql, layout);
}

/**
 * `sql` after the statements that create the module's schema when it isn't
 * `better_supabase` and the module did not write them itself, so a module moved
 * to another schema never creates an object there before the schema exists.
 */
function inOwnSchema(sql: string, ctx: BlockSqlContext): string {
  const preamble = schemaPreamble(ctx);

  return preamble === "" || sql.trim() === "" || sql.includes(preamble)
    ? sql
    : `${preamble}\n${sql}`;
}

/** The module's declared tenant defaults as `seed_<module>_defaults`, if any. */
export function seedDefaultsSql(
  module: BlockSql,
  ctx: BlockSqlContext,
): string {
  const tables = module.seeds?.defaults?.(ctx);

  return tables === undefined || tables.length === 0
    ? ""
    : renderSeedDefaults(
        module.name,
        ctx.fn(seedFunctionName(module.name)),
        ctx.idType,
        tables,
      );
}

/**
 * `sql` over the app's tables: their `create table` becomes the missing
 * columns, and what would change their data rules or access is left out.
 */
export function overApp(
  sql: string,
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string {
  const appTables = appTableSet(ctx);
  const appViews = appTableSet(ctx, ctx.appViews);

  const exposed = new Set(
    ctx.module === "grants"
      ? []
      : (layout.grants ?? []).map(({ table }) =>
          table.includes(".") ? table : `public.${table}`,
        ),
  );

  return withoutExposedGrants(
    withoutAppTablePolicies(
      withoutImpliedUniqueIndexes(
        withoutCoveredIndexes(
          withoutUnmappedColumns(
            withoutUnmappedTables(
              blockNamesOnAppTables(
                withoutAppTableEdits(
                  overAppTables(
                    overAppViews(sql, appViews),
                    appTables,
                    layout.ownColumns,
                  ),
                  appTables,
                ),
                appTables,
                layout.ownUpdatedAtTriggers,
              ),
              ctx.instance,
            ),
            ctx.instance,
          ),
          appTables,
          layout.ownIndexes,
        ),
        appTables,
        layout.ownIndexes,
      ),
      ctx.config.ownTablePolicies === "app" ? appTables : new Set(),
    ),
    exposed,
  );
}
