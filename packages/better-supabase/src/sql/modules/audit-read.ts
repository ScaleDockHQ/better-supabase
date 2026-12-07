import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { hasColumn, impersonators } from "./audit-columns.ts";
import { metadataColumns } from "./audit-metadata.ts";
import { OPERATIONS, modulePermission } from "./permissions-model.ts";

/**
 * The audit log's read policy and its two helpers (ADR 1301). `logColumns` are
 * the log table's logical column names.
 */
export function auditReadPolicy(
  ctx: BlockSqlContext,
  logColumns: readonly string[],
): string {
  const log = ctx.table("log");

  if (!ctx.flag("readPolicy", false)) {
    return ctx.owns("log")
      ? `drop policy if exists bsb_audit_read on ${log};
drop function if exists ${ctx.fn("audit_read_tenants")}();
drop function if exists ${ctx.fn("audit_reads_all")}();`
      : "";
  }

  const c = (logical: string) => ctx.col("log", logical);
  const view = ctx.permission("read", OPERATIONS["audit.read"]);
  const viewAll = modulePermission(ctx, "readAll", OPERATIONS["audit.readAll"]);

  const hidden = new Set(
    impersonators(ctx) === "hide"
      ? ["impersonatedBy", "impersonationReason", "supportSession"]
      : [],
  );

  const readable = [
    ...logColumns
      .filter(
        (logical) => hasColumn(ctx, "log", logical) && !hidden.has(logical),
      )
      .map(c),
    ...metadataColumns(ctx).map(([column]) => sqlIdent(column)),
  ];

  const tenant = c("tenant");

  return `-- Members read their tenant's entries with the ${ctx.permissionKey("read", OPERATIONS["audit.read"])} permission;
-- platform staff read every entry. PL/pgSQL resolves tenant_ids_with and
-- is_platform when it runs, so this file installs before the access module's.
-- Platform staff get every tenant that has entries, listed by a skip scan
-- over the tenant index, so the read policy stays one index condition on the
-- tenant column for everyone (ADR 1301). Security definer: the scan reads the
-- log, which a policy helper can't do under its own policy.
create or replace function ${ctx.fn("audit_read_tenants")}()
returns setof ${ctx.idType}
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if ${ctx.scope.platform(viewAll)} then
    return query with recursive t (id) as (
      (select l.${tenant} from ${log} l where l.${tenant} is not null order by l.${tenant} limit 1)
      union all
      select (select l.${tenant} from ${log} l where l.${tenant} > t.id order by l.${tenant} limit 1)
      from t where t.id is not null
    )
    select t.id from t where t.id is not null;
    return;
  end if;
  return query select t::${ctx.idType} from ${ctx.scope.ids(view)} t;
end;
$$;
create or replace function ${ctx.fn("audit_reads_all")}()
returns boolean
language plpgsql
stable
set search_path = ''
as $$
begin
  return ${ctx.scope.platform(viewAll)};
end;
$$;
revoke execute on function ${ctx.fn("audit_read_tenants")}() from public, anon;
revoke execute on function ${ctx.fn("audit_reads_all")}() from public, anon;
grant execute on function ${ctx.fn("audit_read_tenants")}() to authenticated, service_role;
grant execute on function ${ctx.fn("audit_reads_all")}() to authenticated, service_role;
${renderPolicy(
  makePolicy({
    table: log,
    name: "bsb_audit_read",
    command: "select",
    roles: ["authenticated"],
    // Each arm is an index condition on the tenant column, so a member's read
    // never filters the whole log; an `or (select audit_reads_all())` arm
    // would make every read a full scan (ADR 1301).
    using: `${tenant} = any(array(select ${ctx.fn("audit_read_tenants")}()))
    or (${tenant} is null and (select ${ctx.fn("audit_reads_all")}()))`,
  }),
  { target: log },
)}
${
  hidden.size > 0
    ? `revoke select on ${log} from authenticated;
-- impersonators: "hide" leaves out who acted as the user.
grant select (${readable.join(", ")}) on ${log} to authenticated;`
    : `grant select on ${log} to authenticated;`
}`;
}
