import type { BlockSqlContext } from "../context.ts";

import { SERVICE_CALLER, serviceGrant, fail } from "../shared.ts";

/** The helpers of the workflows module the schedule functions share. */
export interface WorkflowSqlHelpers {
  /** `can()` for the caller on a tenant expression. */
  readonly can: (tenant: string, action: "read" | "run" | "manage") => string;
  /** The grants of a function members and the service role call. */
  readonly callable: (signature: string) => string;
}

/**
 * The schedule functions of the workflows module: create, list, pause, delete,
 * and the claim and advance calls of the tick.
 */
export function scheduleFunctionsSql(
  ctx: BlockSqlContext,
  helpers: WorkflowSqlHelpers,
): string {
  const { can, callable } = helpers;
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const s = ctx.table("schedules");
  const cs = (column: string): string => ctx.col("schedules", column);
  const lastRun = ctx.has("schedules", "lastRunAt");
  const ownSchedules = ctx.owns("schedules");

  // A parameter of create_workflow_schedule. Over the app's table its upsert
  // names the key columns, which a same-named parameter would shadow.
  const arg = (name: string): string =>
    ownSchedules ? name : `create_workflow_schedule.${name}`;

  const scheduleJson = (alias: string): string => `jsonb_build_object(
    'id', ${alias}.${cs("id")},
    'tenant', ${alias}.${cs("tenant")},
    'name', ${alias}.${cs("name")},
    'workflow', ${alias}.${cs("workflow")},
    'input', ${alias}.${cs("input")},
    'cron', ${alias}.${cs("cron")},
    'timezone', ${alias}.${cs("timezone")},
    'nextRunAt', ${alias}.${cs("nextRunAt")},
    'lastRunAt', ${lastRun ? `${alias}.${cs("lastRunAt")}` : "null::timestamptz"},
    'paused', ${alias}.${cs("paused")},
    'createdBy', ${alias}.${cs("createdBy")},
    'createdAt', ${alias}.${cs("createdAt")}
  )`;

  return `-- Creates a schedule, or replaces the one with the same tenant and name.
-- The service role, or workflow.admin in tenant. payload is { input }: the
-- workflow's arguments.
create or replace function ${fn("create_workflow_schedule")}(
  name text,
  workflow text,
  cron text,
  next_run timestamptz,
  payload jsonb default '{}'::jsonb,
  timezone text default 'UTC',
  tenant ${id} default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict ${ownSchedules ? "use_variable" : "use_column"}
declare
  v_row ${s}%rowtype;
begin
  if not (${SERVICE_CALLER} or (${arg("tenant")} is not null and ${can(arg("tenant"), "manage")})) then
    ${fail("WORKFLOW_FORBIDDEN", "You may not schedule workflows here")}
  end if;
  ${ctx.hook("before_workflow_schedule_create", [
    ["text", arg("name")],
    ["text", arg("workflow")],
    [id, arg("tenant")],
  ])}
  insert into ${s} as x (${cs("tenant")}, ${cs("name")}, ${cs("workflow")}, ${cs("input")}, ${cs("cron")}, ${cs("timezone")}, ${cs("nextRunAt")}, ${cs("createdBy")})
  values (${arg("tenant")}, ${arg("name")}, ${arg("workflow")}, coalesce(${arg("payload")} -> 'input', '[]'::jsonb), ${arg("cron")}, coalesce(${arg("timezone")}, 'UTC'), ${arg("next_run")}, (select auth.uid()))
  on conflict ${ownSchedules ? "on constraint workflow_schedules_tenant_name_key" : `(${cs("tenant")}, ${cs("name")})`} do update set
    ${cs("workflow")} = excluded.${cs("workflow")},
    ${cs("input")} = excluded.${cs("input")},
    ${cs("cron")} = excluded.${cs("cron")},
    ${cs("timezone")} = excluded.${cs("timezone")},
    ${cs("nextRunAt")} = excluded.${cs("nextRunAt")},
    ${cs("lockedUntil")} = null
  returning * into v_row;
  ${ctx.hook("after_workflow_schedule_create", [["uuid", `v_row.${cs("id")}`]])}
  return ${scheduleJson("v_row")};
end;
$$;
${callable(`${fn("create_workflow_schedule")}(text, text, text, timestamptz, jsonb, text, ${id})`)}

-- The schedules the caller may read, by name.
create or replace function ${fn("workflow_schedules_list")}(tenant ${id} default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(${scheduleJson("x")} order by x.${cs("name")}), '[]'::jsonb)
  from ${s} x
  where workflow_schedules_list.tenant is null or x.${cs("tenant")} = workflow_schedules_list.tenant;
$$;
${callable(`${fn("workflow_schedules_list")}(${id})`)}

-- Pauses or resumes a schedule; false when there is none the caller manages.
create or replace function ${fn("pause_workflow_schedule")}(schedule uuid, paused boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update ${s} x set ${cs("paused")} = coalesce(paused, true)
  where x.${cs("id")} = schedule
    and (${SERVICE_CALLER} or (x.${cs("tenant")} is not null and ${can(`x.${cs("tenant")}`, "manage")}));
  return found;
end;
$$;
${callable(`${fn("pause_workflow_schedule")}(uuid, boolean)`)}

create or replace function ${fn("delete_workflow_schedule")}(schedule uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from ${s} x
  where x.${cs("id")} = schedule
    and (${SERVICE_CALLER} or (x.${cs("tenant")} is not null and ${can(`x.${cs("tenant")}`, "manage")}));
  return found;
end;
$$;
${callable(`${fn("delete_workflow_schedule")}(uuid)`)}

-- Leases up to batch due schedules for lease seconds:
-- [{ id, tenant, name, workflow, input, cron, timezone, fireAt }].
create or replace function ${fn("claim_due_workflow_schedules")}(lease integer default 60, batch integer default 50)
returns jsonb
language sql
set search_path = ''
as $$
  with due as (
    select ${cs("id")} from ${s}
    where not ${cs("paused")}
      and ${cs("nextRunAt")} <= now()
      and (${cs("lockedUntil")} is null or ${cs("lockedUntil")} < now())
    order by ${cs("nextRunAt")}
    limit greatest(coalesce(batch, 50), 1)
    for update skip locked
  ),
  leased as (
    update ${s} x set ${cs("lockedUntil")} = now() + make_interval(secs => greatest(coalesce(lease, 60), 1))
    from due where x.${cs("id")} = due.${cs("id")}
    returning x.*
  )
  select coalesce(jsonb_agg(${scheduleJson("leased")} || jsonb_build_object('fireAt', leased.${cs("nextRunAt")}) order by leased.${cs("nextRunAt")}), '[]'::jsonb)
  from leased;
$$;
${serviceGrant(`${fn("claim_due_workflow_schedules")}(integer, integer)`)}

-- Records a fire and moves the schedule to next_run. false when another tick
-- already advanced it past fired.
create or replace function ${fn("advance_workflow_schedule")}(schedule uuid, fired timestamptz, next_run timestamptz)
returns boolean
language plpgsql
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update ${s} x set ${lastRun ? `${cs("lastRunAt")} = fired, ` : ""}${cs("nextRunAt")} = next_run, ${cs("lockedUntil")} = null
  where x.${cs("id")} = schedule and x.${cs("nextRunAt")} = fired;
  return found;
end;
$$;
${serviceGrant(`${fn("advance_workflow_schedule")}(uuid, timestamptz, timestamptz)`)}
`;
}
