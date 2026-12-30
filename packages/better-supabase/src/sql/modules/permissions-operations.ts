import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlLayout } from "../module-types.ts";

import { operationPermission } from "../../core/operations.ts";
import { sqlString } from "../../core/template.ts";
import { operationLookup } from "../block-manifest-sql.ts";
import { writesManifest } from "../block-manifest.ts";
import { moduleContext } from "../module-context.ts";
import { INTERACTIVE_ONLY_OPERATIONS } from "./permissions-model.ts";
import { ownOperationKeys } from "./permissions-own-keys.ts";

/**
 * The permission key of every operation the layout knows: each installed
 * module's `OPERATIONS` after `blocks.<name>.permissions` renames, with the
 * provider's `authorization.operations` over them.
 */
function operationKeys(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): ReadonlyMap<string, string> {
  const keys = new Map<string, string>();

  for (const module of ctx.installedModules) {
    const of = moduleContext(module, layout, ctx.installedModules);

    for (const [action, key] of Object.entries(ownOperationKeys(of))) {
      keys.set(`${module}.${action}`, key);
    }
  }

  const operations = layout.accessProvider?.operations;

  for (const name of Object.keys(operations ?? {})) {
    const key = operationPermission(operations, name, keys.get(name));

    if (key !== undefined) {
      keys.set(name, key);
    }
  }

  return keys;
}

/**
 * The permission keys only a signed-in user gets: the installed
 * `INTERACTIVE_ONLY_OPERATIONS` after renames, with
 * `authorization.delegation.interactiveOnly` and
 * `blocks.permissions.interactiveOnly`.
 */
export function interactiveOnlyKeys(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): readonly string[] {
  const keys = operationKeys(ctx, layout);

  return [
    ...new Set([
      ...INTERACTIVE_ONLY_OPERATIONS.flatMap((op) => keys.get(op) ?? []),
      ...(layout.delegationInteractiveOnly ?? []),
      ...(ctx.modules.permissions?.interactiveOnly ?? []),
    ]),
  ].toSorted();
}

/**
 * The keys `operation_permission` holds itself: the ones the provider's table
 * sets, and those of a block that writes no file of its own.
 */
function sharedKeys(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): readonly (readonly [string, string])[] {
  const provided = layout.accessProvider?.operations ?? {};

  const unwritten = new Set(
    ctx.installedModules.filter(
      (module) =>
        !writesManifest(
          moduleContext(module, layout, ctx.installedModules),
          layout,
        ),
    ),
  );

  return [...operationKeys(ctx, layout)]
    .filter(
      ([name]) =>
        Object.hasOwn(provided, name) ||
        unwritten.has(name.split(".")[0] ?? ""),
    )
    .toSorted(([a], [b]) => a.localeCompare(b));
}

/**
 * `operation_permission(op)`: the key an operation checks, `null` for one
 * nobody declared.
 */
export function operationsSql(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string {
  const keys = sharedKeys(ctx, layout);

  const shared =
    keys.length === 0
      ? ""
      : `v_key := case op
    ${keys.map(([name, key]) => `when ${sqlString(name)} then ${sqlString(key)}`).join("\n    ")}
  end;
  if v_key is not null then
    return v_key;
  end if;
  `;

  return `
-- The permission key an operation (<module>.<action>, or a name in
-- authorization.operations) checks, after renames and the provider's table.
-- Each block's own manifest (block_manifest_<block>) holds its keys. Null for an
-- operation nobody declared, which callers refuse.
create or replace function better_supabase.operation_permission(op text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_key text;
begin
  ${shared}${operationLookup("better_supabase.operation_permission(text)")}
end;
$$;`;
}
