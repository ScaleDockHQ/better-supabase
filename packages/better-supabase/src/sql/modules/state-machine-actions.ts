import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { Machine, MachineAction } from "./state-machine-options.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { asColumnType } from "../column-type.ts";
import { fail, quotedTable, SERVICE_CALLER, userGrant } from "../shared.ts";

const textArray = (values: readonly string[]): string =>
  values.length === 0
    ? "'{}'::text[]"
    : `array[${values.map(sqlString).join(", ")}]::text[]`;

const idMatches = (item: Machine, alias: string, param: string): string =>
  item.idType === undefined
    ? `${alias}.${sqlIdent(item.idColumn)}::text = ${param}`
    : `${alias}.${sqlIdent(item.idColumn)} = better_supabase.try_cast(${param}, null::${item.idType})`;

function actionEntrySql(
  ctx: BlockSqlContext,
  item: Machine,
  action: MachineAction,
): string {
  const fromList = textArray(action.from);

  const toValue =
    typeof action.to === "string"
      ? sqlString(action.to)
      : `to_jsonb(${textArray(action.to.oneOf)})`;

  const permCheck =
    action.permission === undefined
      ? ""
      : ` when not (${SERVICE_CALLER} or ${ctx.can("tenant", "v_tenant", sqlString(action.permission))}) then jsonb_build_object('code', 'STATE_TRANSITION_FORBIDDEN', 'message', 'permission required')`;

  const fnCheck =
    action.check === undefined
      ? ""
      : ` when not coalesce(${action.check}((select s from ${quotedTable(item.table)} s where ${idMatches(item, "s", "status_state.subject_id")})), false) then jsonb_build_object('code', 'STATE_GUARD_FAILED', 'message', 'guard check failed')`;

  const blockedExpr = `case when v_paused then jsonb_build_object('code', 'STATE_PAUSED', 'message', 'record is paused') when not (v_status = any(${fromList})) then jsonb_build_object('code', 'STATE_TRANSITION_INVALID', 'message', 'action is not allowed from current status')${permCheck}${fnCheck} else null end`;
  const availableExpr = `(${blockedExpr} is null)`;

  return `jsonb_build_object('name', ${sqlString(action.name)}, 'to', ${toValue}, 'available', ${availableExpr}, 'blocked', ${blockedExpr}, 'requiresApproval', ${action.requiresApproval === true ? "true" : "false"}, 'risk', ${action.risk === undefined ? "null" : sqlString(action.risk)})`;
}

/** Builds the `actions` JSON array expression inside `status_state`. */
export function actionsJsonFor(ctx: BlockSqlContext, item: Machine): string {
  const actions = item.actions ?? [];

  if (actions.length > 0) {
    return `jsonb_build_array(${actions.map((action) => actionEntrySql(ctx, item, action)).join(", ")})`;
  }

  // Synthesize action entries from transitions when no named actions are declared.
  const targets = [...new Set(Object.values(item.transitions).flat())];

  if (targets.length === 0) {
    return "'[]'::jsonb";
  }

  const synthesized = targets.map((to): MachineAction => {
    const from = Object.entries(item.transitions)
      .filter(([, list]) => list.includes(to))
      .map(([status]) => status);

    const requiresApproval = from.some(
      (f) => item.requiresApproval[f]?.includes(to) === true,
    );

    const guard = item.guards.find((g) => g.to === to && from.includes(g.from));

    return {
      name: to,
      from,
      to,
      requiresApproval,
      ...(guard?.permission === undefined
        ? {}
        : { permission: guard.permission }),
      ...(guard?.check === undefined ? {} : { check: guard.check }),
    };
  });

  return `jsonb_build_array(${synthesized.map((action) => actionEntrySql(ctx, item, action)).join(", ")})`;
}

function actionBranchSql(
  ctx: BlockSqlContext,
  item: Machine,
  action: MachineAction,
): string {
  const target = quotedTable(item.table);
  const col = sqlIdent(item.column);
  const fromList = textArray(action.from);

  const lockOn =
    item.lock === undefined
      ? ""
      : `\n        perform set_config(${sqlString(item.lock.setting)}, ${sqlString(item.lock.value)}, true);`;

  const lockOff =
    item.lock === undefined
      ? ""
      : `\n        perform set_config(${sqlString(item.lock.setting)}, '', true);`;

  const permGate =
    action.permission === undefined
      ? ""
      : `\n        if not (${SERVICE_CALLER} or ${ctx.can("tenant", "v_tenant", sqlString(action.permission))}) then ${fail("STATE_TRANSITION_FORBIDDEN", "permission required", "42501")} end if;`;

  let body: string;

  if (action.run === undefined) {
    const toStatus =
      typeof action.to === "string" ? action.to : action.to.oneOf[0]!;

    body = `
        v_to := ${sqlString(toStatus)};
        v_result := '{}'::jsonb;
        update ${target} s set ${col} = ${asColumnType(target, item.column, "v_to")}
        where ${idMatches(item, "s", "run_action.subject_id")};`;
  } else {
    const allowedTargets =
      typeof action.to === "string" ? [action.to] : action.to.oneOf;

    body = `
        v_result := ${action.run}(v_tenant, run_action.subject_id, coalesce(run_action.input, '{}'::jsonb));
        v_to := coalesce(v_result ->> 'to', ${typeof action.to === "string" ? sqlString(action.to) : "null"});
        if v_to is null or not (v_to = any(${textArray(allowedTargets)})) then
          ${fail("STATE_TRANSITION_INVALID", "action function returned an invalid target status", "22023")}
        end if;
        update ${target} s set ${col} = ${asColumnType(target, item.column, "v_to")}
        where ${idMatches(item, "s", "run_action.subject_id")};`;
  }

  return `      when ${sqlString(action.name)} then
        if not (v_from = any(${fromList})) then
          ${fail("STATE_TRANSITION_INVALID", "action is not allowed from current status", "22023")}
        end if;${permGate}${lockOn}${body}${lockOff}`;
}

/**
 * Renders `status_action_requests` and `run_action(...)` for machines with
 * named actions.
 */
export function runActionSql(
  ctx: BlockSqlContext,
  list: readonly Machine[],
): string {
  const reqTable = ctx.table("actionRequests");
  const tc = ctx.colName("history", "tenant");

  const machineBranches = list
    .map((item) => {
      const target = quotedTable(item.table);
      const col = sqlIdent(item.column);
      const actions = item.actions ?? [];

      const actionDispatch =
        actions.length === 0
          ? `      ${fail("STATE_ACTION_UNKNOWN", "unknown action for this machine", "22023")}`
          : `      case run_action.action
${actions.map((action) => actionBranchSql(ctx, item, action)).join("\n")}
      else
        ${fail("STATE_ACTION_UNKNOWN", "unknown action for this machine", "22023")}
      end case;`;

      return `    when ${sqlString(item.name)} then
      select s.${col}::text, s.${sqlIdent(item.tenantColumn)}::text
      into v_from, v_tenant
      from ${target} s
      where ${idMatches(item, "s", "run_action.subject_id")};
      if not found then
        ${fail("STATE_SUBJECT_NOT_FOUND", "subject was not found", "P0002")}
      end if;
      if run_action.expected_status is not null and v_from is distinct from run_action.expected_status then
        ${fail("STATE_STATUS_UNEXPECTED", "record status changed since it was read", "BS409")}
      end if;
      if run_action.idempotency_key is not null then
        perform pg_advisory_xact_lock(hashtextextended('state_machine.action:' || v_tenant || ':' || run_action.idempotency_key, 0));
        select r.result into v_cached
        from ${reqTable} r
        where r.${tc} = v_tenant and r.idempotency_key = run_action.idempotency_key;
        if found then
          return v_cached;
        end if;
      end if;
      perform set_config('better_supabase.transition_reason', coalesce(run_action.reason, ''), true);
      perform set_config('better_supabase.transition_action', run_action.action, true);
${actionDispatch}
      perform set_config('better_supabase.transition_reason', '', true);
      perform set_config('better_supabase.transition_action', '', true);
      v_out := jsonb_build_object(
        'action', run_action.action,
        'from', v_from,
        'to', v_to,
        'version', now(),
        'result', coalesce(v_result, '{}'::jsonb)
      );
      if run_action.idempotency_key is not null then
        insert into ${reqTable} (${tc}, subject_type, subject_id, action, idempotency_key, result)
        values (v_tenant, run_action.subject_type, run_action.subject_id, run_action.action, run_action.idempotency_key, v_out)
        on conflict (${tc}, idempotency_key) do nothing;
      end if;
      return v_out;`;
    })
    .join("\n");

  return `
create table if not exists ${reqTable} (
  ${tc} text not null,
  subject_type text not null,
  subject_id text not null,
  action text not null,
  idempotency_key text not null,
  result jsonb not null,
  created_at timestamptz not null default now(),
  primary key (${tc}, idempotency_key)
);
alter table ${reqTable} enable row level security;

-- Runs one named machine action with idempotency, expected status and lock handling.
drop function if exists ${ctx.fn("run_action")}(text, text, text, jsonb, text, timestamptz, text, text);
create or replace function ${ctx.fn("run_action")}(
  subject_type text,
  subject_id text,
  action text,
  input jsonb default '{}'::jsonb,
  idempotency_key text default null,
  expected_version timestamptz default null,
  expected_status text default null,
  reason text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_tenant text;
  v_result jsonb;
  v_cached jsonb;
  v_out jsonb;
begin
${
  list.length === 0
    ? `  ${fail("STATE_MACHINE_UNKNOWN", "unknown state machine", "22023")}`
    : `  case run_action.subject_type
${machineBranches}
  else
    ${fail("STATE_MACHINE_UNKNOWN", "unknown state machine", "22023")}
  end case;`
}
end;
$$;
${userGrant(`${ctx.fn("run_action")}(text, text, text, jsonb, text, timestamptz, text, text)`)}`;
}

/** Batched `status_state` for up to 200 ids of one subject_type, as the caller. */
export function statusStatesSql(ctx: BlockSqlContext): string {
  return `
-- Batched status_state for up to 200 ids of one subject_type, as the caller.
create or replace function ${ctx.fn("status_states")}(subject_type text, subject_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    jsonb_object_agg(
      id,
      ${ctx.fn("status_state")}(status_states.subject_type, id)
    ),
    '{}'::jsonb
  )
  from unnest(coalesce(status_states.subject_ids[1:200], '{}'::text[])) as id;
$$;
${userGrant(`${ctx.fn("status_states")}(text, text[])`)}`;
}

/** Contract functions for the `state-machine` SQL module. */
export function stateMachineContract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "transition",
      args: ["text", "text", "text", "text", "jsonb"],
      returns: "boolean",
    },
    {
      name: "pause_lifecycle",
      args: ["text", "text", "timestamp with time zone", "text"],
      returns: "boolean",
    },
    { name: "resume_lifecycle", args: ["text", "text"], returns: "boolean" },
    {
      name: "set_lifecycle_flag",
      args: ["text", "text", "text", "boolean"],
      returns: "boolean",
    },
    { name: "status_state", args: ["text", "text"], returns: "jsonb" },
    { name: "status_states", args: ["text", "text[]"], returns: "jsonb" },
    {
      name: "run_action",
      args: [
        "text",
        "text",
        "text",
        "jsonb",
        "text",
        "timestamp with time zone",
        "text",
        "text",
      ],
      returns: "jsonb",
    },
    {
      name: "list_status_history",
      args: ["text", "text", "timestamp with time zone", "text", "integer"],
      returns: "jsonb",
    },
    { name: "list_status_stages", args: ["text", "text"], returns: "jsonb" },
  ];
}
