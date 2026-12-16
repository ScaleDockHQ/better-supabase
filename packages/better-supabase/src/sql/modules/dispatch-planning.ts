import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { rowScopeFilter } from "../row-scope-checks.ts";
import { conflict, fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The phase and dependency tables a planner reads to plan work orders. */
export function planningTables(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const orders = ctx.table("workOrders");
  const phases = ctx.table("phases");
  const deps = ctx.table("dependencies");
  const w = (column: string): string => ctx.col("workOrders", column);
  const p = (column: string): string => ctx.col("phases", column);
  const d = (column: string): string => ctx.col("dependencies", column);
  const read = ctx.permission("read", moduleOperations("dispatch").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  return `
-- The phases of a work order, each measured in hours, for the planner.
create table if not exists ${phases} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("workOrder")} uuid not null references ${orders} (${w("id")}) on delete cascade,
  ${p("position")} integer not null check (${p("position")} >= 0),
  ${p("label")} text not null check (length(${p("label")}) between 1 and 200),
  ${p("hours")} numeric(8, 2) not null check (${p("hours")} > 0),
  ${p("resource")} uuid,
  unique (${p("workOrder")}, ${p("position")})
);
${lockModuleTable(ctx, "phases", { read: true })}
${readPolicy("phases", phases, p("tenant"))}

-- A work order that starts after another ends, and what happens to it when
-- the other one moves: shift along, hold, or only warn.
create table if not exists ${deps} (
  ${d("tenant")} ${ctx.idType} not null,
  ${d("workOrder")} uuid not null references ${orders} (${w("id")}) on delete cascade,
  ${d("dependsOn")} uuid not null references ${orders} (${w("id")}) on delete cascade,
  ${d("behavior")} text not null default 'warn' check (${d("behavior")} in ('shift', 'hold', 'warn')),
  primary key (${d("workOrder")}, ${d("dependsOn")}),
  check (${d("workOrder")} <> ${d("dependsOn")})
);
create index if not exists ${index("dependencies", "tenant_idx")} on ${deps} (${d("tenant")});
create index if not exists ${index("dependencies", "other_idx")} on ${deps} (${d("dependsOn")});${
    ctx.owns("dependencies")
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("dependencies").name}_pair_key`)} on ${deps} (${d("workOrder")}, ${d("dependsOn")});`
  }
${lockModuleTable(ctx, "dependencies", { read: true })}
${readPolicy("dependencies", deps, d("tenant"))}
`;
}

/** The functions that save phases and dependencies and read the plan inputs. */
export function planningFunctions(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const orders = ctx.table("workOrders");
  const phases = ctx.table("phases");
  const deps = ctx.table("dependencies");
  const w = (column: string): string => ctx.col("workOrders", column);
  const p = (column: string): string => ctx.col("phases", column);
  const d = (column: string): string => ctx.col("dependencies", column);
  const fn = (name: string): string => ctx.fn(name);
  const ops = moduleOperations("dispatch");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const missing = fail(
    "DISPATCH_WORK_ORDER_NOT_FOUND",
    "no such work order you can change",
    "P0002",
  );

  const scopes = rowScopeFilter(ctx, orders);

  const phaseJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${p("id")}, 'workOrderId', ${row}.${p("workOrder")}, 'position', ${row}.${p("position")}, 'label', ${row}.${p("label")}, 'hours', ${row}.${p("hours")}::text, 'resourceId', ${row}.${p("resource")})`;

  const depJson = (row: string): string =>
    `jsonb_build_object('workOrderId', ${row}.${d("workOrder")}, 'dependsOn', ${row}.${d("dependsOn")}, 'behavior', ${row}.${d("behavior")})`;

  return `
-- Replaces the phases of a work order: phases is [{ label, hours (above zero),
-- resourceId }]. Needs dispatch.manage.
create or replace function ${fn("save_work_order_phases")}(order_id uuid, phase_list jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order ${orders}%rowtype;
  v_phase jsonb;
  v_position integer := 0;
begin
  select * into v_order from ${orders} x where x.${w("id")} = save_work_order_phases.order_id;
  if not found or not ${can(`v_order.${w("tenant")}`, manage)} then
    ${missing}
  end if;
  if save_work_order_phases.phase_list is null or jsonb_typeof(save_work_order_phases.phase_list) <> 'array' then
    ${fail("DISPATCH_WORK_ORDER_PHASE_INVALID", "phases must be a list", "22023")}
  end if;
  delete from ${phases} x where x.${p("workOrder")} = v_order.${w("id")};
  begin
    for v_phase in select value from jsonb_array_elements(save_work_order_phases.phase_list) loop
      insert into ${phases} (${p("tenant")}, ${p("workOrder")}, ${p("position")}, ${p("label")}, ${p("hours")}, ${p("resource")})
      values (v_order.${w("tenant")}, v_order.${w("id")}, v_position, coalesce(v_phase ->> 'label', ''), (v_phase ->> 'hours')::numeric, (v_phase ->> 'resourceId')::uuid);
      v_position := v_position + 1;
    end loop;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    ${fail("DISPATCH_WORK_ORDER_PHASE_INVALID", "a phase has a label and hours above zero", "22023")}
  end;
  return (select coalesce(jsonb_agg(${phaseJson("y")} order by y.${p("position")}), '[]'::jsonb) from ${phases} y where y.${p("workOrder")} = v_order.${w("id")});
end;
$$;
${userGrant(`${fn("save_work_order_phases")}(uuid, jsonb)`)}

-- Makes a work order depend on another one in the same organization. behavior
-- is shift, hold or warn (default warn). A dependency that would close a loop
-- fails. Needs dispatch.manage.
create or replace function ${fn("set_work_order_dependency")}(order_id uuid, blocker_id uuid, behavior text default 'warn')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order ${orders}%rowtype;
  v_other ${orders}%rowtype;
  v_row ${deps}%rowtype;
begin
  select * into v_order from ${orders} x where x.${w("id")} = set_work_order_dependency.order_id;
  if not found or not ${can(`v_order.${w("tenant")}`, manage)} then
    ${missing}
  end if;
  ${loadRecordUnguarded(`select * into v_other from ${orders} x where x.${w("id")} = set_work_order_dependency.blocker_id and x.${w("tenant")} = v_order.${w("tenant")};`, missing, "parent record")}
  if coalesce(set_work_order_dependency.behavior, 'warn') not in ('shift', 'hold', 'warn') then
    ${fail("DISPATCH_WORK_ORDER_DEPENDENCY_INVALID", "behavior is shift, hold or warn", "22023")}
  end if;
  if v_order.${w("id")} = v_other.${w("id")} or exists (
    with recursive chain(id) as (
      select v_other.${w("id")}
      union
      select z.${d("dependsOn")} from ${deps} z join chain c on z.${d("workOrder")} = c.id
    )
    select 1 from chain where id = v_order.${w("id")}
  ) then
    ${conflict("DISPATCH_WORK_ORDER_DEPENDENCY_LOOP", "a work order cannot depend on itself, directly or through others")}
  end if;
  insert into ${deps} (${d("tenant")}, ${d("workOrder")}, ${d("dependsOn")}, ${d("behavior")})
  values (v_order.${w("tenant")}, v_order.${w("id")}, v_other.${w("id")}, coalesce(set_work_order_dependency.behavior, 'warn'))
  on conflict (${d("workOrder")}, ${d("dependsOn")}) do update set ${d("behavior")} = excluded.${d("behavior")}
  returning * into v_row;
  return ${depJson("v_row")};
end;
$$;
${userGrant(`${fn("set_work_order_dependency")}(uuid, uuid, text)`)}

-- Removes a dependency. Returns whether there was one. Needs dispatch.manage.
create or replace function ${fn("remove_work_order_dependency")}(order_id uuid, blocker_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order ${orders}%rowtype;
begin
  select * into v_order from ${orders} x where x.${w("id")} = remove_work_order_dependency.order_id;
  if not found or not ${can(`v_order.${w("tenant")}`, manage)} then
    ${missing}
  end if;
  delete from ${deps} x where x.${d("workOrder")} = v_order.${w("id")} and x.${d("dependsOn")} = remove_work_order_dependency.blocker_id;
  return found;
end;
$$;
${userGrant(`${fn("remove_work_order_dependency")}(uuid, uuid)`)}

-- The phases and dependencies of an organization's work orders, for the
-- planner. Needs dispatch.read.
create or replace function ${fn("get_work_order_plan_inputs")}(tenant ${ctx.idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("get_work_order_plan_inputs.tenant", read)} then
    ${fail("DISPATCH_FORBIDDEN", "not allowed to read the dispatch plan")}
  end if;
  return jsonb_build_object(
    'phases', (select coalesce(jsonb_agg(${phaseJson("y")} order by y.${p("workOrder")}, y.${p("position")}), '[]'::jsonb) from ${phases} y where y.${p("tenant")} = get_work_order_plan_inputs.tenant${scopes.visibleId(`y.${p("workOrder")}`)}),
    'dependencies', (select coalesce(jsonb_agg(${depJson("z")} order by z.${d("workOrder")}, z.${d("dependsOn")}), '[]'::jsonb) from ${deps} z where z.${d("tenant")} = get_work_order_plan_inputs.tenant${scopes.visibleId(`z.${d("workOrder")}`)}${scopes.visibleId(`z.${d("dependsOn")}`)}));
end;
$$;
${userGrant(`${fn("get_work_order_plan_inputs")}(${ctx.idType})`)}
`;
}
