import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { recordGuard } from "../record-guard.ts";
import { fail } from "../shared.ts";

/**
 * The target tenant of a clone: `overrides.tenantId` when
 * `instantiate_template` sets it, else the source's tenant. Another tenant is
 * only reachable from a row a template owns (or by the service role), so a user
 * cannot copy a row from a tenant they cannot read.
 */
export function cloneTenant(
  ctx: BlockSqlContext,
  spec: {
    readonly fn: string;
    readonly code: string;
    readonly source: string;
    readonly tenant: string;
    readonly owned: string;
    readonly service: string;
    readonly can: string;
    readonly message: string;
    /**
     * Reads the source, with the function's answer for a source id that doesn't
     * exist: a caller without the permission gets that answer.
     */
    readonly hide?: { readonly read: string; readonly missing: string };
  },
): string {
  const hide = spec.hide
    ? `${recordGuard({
        scope: ctx.scope,
        tenant: `${spec.source}.${spec.tenant}`,
        read: spec.hide.read,
        missing: spec.hide.missing,
        forbidden: "",
        service: spec.service,
      })}
  `
    : "";

  return `${hide}v_tenant := coalesce(nullif(coalesce(${spec.fn}.overrides, '{}'::jsonb) ->> 'tenantId', '')::${ctx.idType}, ${spec.source}.${spec.tenant});
  if v_tenant is distinct from ${spec.source}.${spec.tenant} and not (${spec.service} or ${spec.owned}) then
    ${fail(spec.code, spec.message)}
  end if;
  if not (${spec.service} or ${ctx.scope.can("v_tenant", spec.can)}) then
    ${fail(spec.code, spec.message)}
  end if;`;
}

/**
 * `'name', value` pairs for the header columns of `alias` the table has, in the
 * attribute names `create_*` takes, so a clone copies the whole header and not
 * only its title and currency.
 */
export function headerPairs(
  ctx: BlockSqlContext,
  table: string,
  alias: string,
  column: (logical: string) => string,
  attrs: readonly (readonly [string, string])[],
): string {
  return attrs
    .filter(([logical]) => ctx.has(table, logical))
    .map(([logical, name]) => `'${name}', ${alias}.${column(logical)}`)
    .join(", ");
}

/** The `company` and `contact` attrs, null when the source has no such party. */
export function partyPairs(
  ctx: BlockSqlContext,
  table: string,
  alias: string,
  column: (logical: string) => string,
): string {
  return (["company", "contact"] as const)
    .filter(
      (kind) => ctx.has(table, `${kind}Type`) && ctx.has(table, `${kind}Id`),
    )
    .map(
      (kind) =>
        `'${kind}', case when ${alias}.${column(`${kind}Id`)} is null then null else jsonb_build_object('type', ${alias}.${column(`${kind}Type`)}, 'id', ${alias}.${column(`${kind}Id`)}) end`,
    )
    .join(", ");
}

/**
 * The `after_<entity>_clone` hook call. The hook gets the new record's id, the
 * source's id and the overrides (`(new_id uuid, source uuid, overrides
 * jsonb)`), so it can copy app columns from the source without a stack kept by
 * the before hook. A hook with only the new id (`(new_id uuid)`) still runs
 * when the app defines no three-argument one.
 */
export function afterCloneHook(
  ctx: BlockSqlContext,
  name: string,
  args: {
    readonly created: string;
    readonly source: string;
    readonly overrides: string;
  },
): string {
  const target = ctx.hookTarget(name);

  return `declare
    v_hook regprocedure := to_regprocedure(${sqlString(`${target}(uuid, uuid, jsonb)`)});
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::jsonb)', v_hook::oid::regproc)
        using ${args.created}, ${args.source}, ${args.overrides};
    else
      v_hook := to_regprocedure(${sqlString(`${target}(uuid)`)});
      if v_hook is not null then
        execute format('select %s($1::uuid)', v_hook::oid::regproc)
          using ${args.created};
      end if;
    end if;
  end;`;
}
