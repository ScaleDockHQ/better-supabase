import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded, recordGuard } from "../record-guard.ts";
import { conflict, fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

const METHODS = [
  "fixed_price",
  "time_and_materials",
  "hours_card",
  "subscription",
  "per_phase",
] as const;

const INTERVALS = ["monthly", "quarterly", "yearly"] as const;

const CHANGE_STATUSES = [
  "draft",
  "submitted",
  "approved",
  "rejected",
  "withdrawn",
] as const;

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/** The tables of billing methods, phase fees and change orders. */
export function billingTablesSql(ctx: BlockSqlContext): string {
  const budgets = ctx.table("budgets");
  const methods = ctx.table("billingMethods");
  const phases = ctx.table("phaseFees");
  const changes = ctx.table("changeOrders");
  const cards = ctx.of("billable-time").table("hoursCards");
  const cardId = ctx.of("billable-time").col("hoursCards", "id");
  const b = (column: string): string => ctx.col("budgets", column);
  const m = (column: string): string => ctx.col("billingMethods", column);
  const f = (column: string): string => ctx.col("phaseFees", column);
  const c = (column: string): string => ctx.col("changeOrders", column);
  const read = ctx.permission("read", moduleOperations("project-budgets").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  const lock = (table: string): string =>
    `alter table ${table} enable row level security;
revoke all on ${table} from public, anon, authenticated;
grant select on ${table} to authenticated;
grant all on ${table} to service_role;`;

  return `
-- How a project is billed, next to its budget: one row per budget.
create table if not exists ${methods} (
  ${m("budget")} uuid primary key references ${budgets} (${b("id")}) on delete cascade,
  ${m("tenant")} ${ctx.idType} not null,
  ${m("method")} text not null check (${m("method")} in (${list(METHODS)})),
  -- The prepaid card that pays for time under the hours_card method.
  ${m("card")} uuid references ${cards} (${cardId}) on delete set null,
  -- The fee per period under the subscription method, in minor units.
  ${m("fee")} bigint check (${m("fee")} is null or ${m("fee")} >= 0),
  ${m("interval")} text check (${m("interval")} in (${list(INTERVALS)})),
  ${m("startsOn")} date,
  ${m("endsOn")} date,
  ${m("lastBilledPeriod")} date,
  ${m("updatedAt")} timestamptz not null default now(),
  check (${m("method")} <> 'subscription' or (${m("fee")} is not null and ${m("interval")} is not null and ${m("startsOn")} is not null)),
  check (${m("method")} <> 'hours_card' or ${m("card")} is not null)
);
create index if not exists ${index("billingMethods", "tenant_idx")} on ${methods} (${m("tenant")});
create index if not exists ${index("billingMethods", "card_idx")} on ${methods} (${m("card")});
${lock(methods)}
${readPolicy("billingMethods", methods, m("tenant"))}

-- A phase of a project billed on its own, under the per_phase method.
create table if not exists ${phases} (
  ${f("id")} uuid primary key default gen_random_uuid(),
  ${f("tenant")} ${ctx.idType} not null,
  ${f("budget")} uuid not null references ${budgets} (${b("id")}) on delete cascade,
  ${f("position")} integer not null check (${f("position")} >= 0),
  ${f("label")} text not null check (length(${f("label")}) between 1 and 200),
  ${f("amount")} bigint not null check (${f("amount")} >= 0),
  ${f("completedAt")} timestamptz,
  ${f("billedAt")} timestamptz,
  unique (${f("budget")}, ${f("position")}),
  check (${f("billedAt")} is null or ${f("completedAt")} is not null)
);
${lock(phases)}
${readPolicy("phaseFees", phases, f("tenant"))}

-- Extra work and reduced work (meer- en minderwerk) on a budget. A change is
-- a positive amount of hours and money in one direction; only an approved one
-- moves the budget.
create table if not exists ${changes} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("budget")} uuid not null references ${budgets} (${b("id")}) on delete cascade,
  ${c("number")} integer not null check (${c("number")} > 0),
  ${c("title")} text not null check (length(${c("title")}) between 1 and 200),
  ${c("kind")} text not null check (${c("kind")} in ('addition', 'reduction')),
  ${c("hours")} numeric not null default 0 check (${c("hours")} >= 0),
  ${c("amount")} bigint not null default 0 check (${c("amount")} >= 0),
  ${c("reason")} text,
  ${c("status")} text not null default 'draft' check (${c("status")} in (${list(CHANGE_STATUSES)})),
  ${c("submittedAt")} timestamptz,
  ${c("decidedBy")} uuid,
  ${c("decidedAt")} timestamptz,
  ${c("decisionNote")} text,
  ${c("createdBy")} uuid,
  ${c("createdAt")} timestamptz not null default now(),
  unique (${c("budget")}, ${c("number")}),
  check (${c("hours")} > 0 or ${c("amount")} > 0)
);
create index if not exists ${index("changeOrders", "budget_idx")} on ${changes} (${c("budget")}, ${c("status")});
create index if not exists ${index("changeOrders", "tenant_idx")} on ${changes} (${c("tenant")});
${lock(changes)}
${readPolicy("changeOrders", changes, c("tenant"))}
`;
}

/** The functions of billing methods, phase fees and change orders. */
export function billingFunctionsSql(ctx: BlockSqlContext): string {
  const budgets = ctx.table("budgets");
  const methods = ctx.table("billingMethods");
  const phases = ctx.table("phaseFees");
  const changes = ctx.table("changeOrders");
  const b = (column: string): string => ctx.col("budgets", column);
  const m = (column: string): string => ctx.col("billingMethods", column);
  const f = (column: string): string => ctx.col("phaseFees", column);
  const c = (column: string): string => ctx.col("changeOrders", column);
  const fn = (name: string): string => ctx.fn(name);
  const ops = moduleOperations("project-budgets");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const methodJson = (row: string, budget: string): string =>
    `jsonb_build_object('budgetId', ${row}.${m("budget")}, 'projectId', ${budget}.${b("project")}, 'organizationId', ${row}.${m("tenant")}, 'method', ${row}.${m("method")}, 'hoursCardId', ${row}.${m("card")}, 'fee', ${row}.${m("fee")}::text, 'interval', ${row}.${m("interval")}, 'startsOn', ${row}.${m("startsOn")}, 'endsOn', ${row}.${m("endsOn")}, 'lastBilledPeriod', ${row}.${m("lastBilledPeriod")}, 'updatedAt', ${row}.${m("updatedAt")},
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y.${f("id")}, 'label', y.${f("label")}, 'amount', y.${f("amount")}::text, 'completedAt', y.${f("completedAt")}, 'billedAt', y.${f("billedAt")}) order by y.${f("position")}), '[]'::jsonb) from ${phases} y where y.${f("budget")} = ${row}.${m("budget")}))`;

  const changeJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'budgetId', ${row}.${c("budget")}, 'number', ${row}.${c("number")}, 'title', ${row}.${c("title")}, 'kind', ${row}.${c("kind")}, 'hours', ${row}.${c("hours")}::text, 'amount', ${row}.${c("amount")}::text, 'reason', ${row}.${c("reason")}, 'status', ${row}.${c("status")}, 'submittedAt', ${row}.${c("submittedAt")}, 'decidedBy', ${row}.${c("decidedBy")}, 'decidedAt', ${row}.${c("decidedAt")}, 'decisionNote', ${row}.${c("decisionNote")}, 'createdBy', ${row}.${c("createdBy")}, 'createdAt', ${row}.${c("createdAt")})`;

  const changeRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${c("tenant")}, 'id', ${row}.${c("id")}, 'budgetId', ${row}.${c("budget")}, 'kind', ${row}.${c("kind")})`,
      subject: `'change-orders/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}`,
      audit: {
        category: "billing",
        targetType: "change_order",
        recordId: `${row}.${c("id")}::text`,
        targetLabel: `${row}.${c("title")}`,
        summary,
      },
    });

  const budgetOf = (project: string, into: string): string => `
  select * into ${into} from ${budgets} x where x.${b("project")} = ${project};
  if not found or not ${can(`${into}.${b("tenant")}`, read)} then
    ${fail("PROJECT_BUDGET_NOT_FOUND", "the project has no budget", "P0002")}
  end if;`;

  // A reader without read access gets the same answer as for a missing budget;
  // a reader without manage gets a refusal.
  const manageGuard = (budget: string): string => `
  ${recordGuard({
    scope: ctx.scope,
    tenant: `${budget}.${b("tenant")}`,
    read,
    write: manage,
    missing: fail(
      "PROJECT_BUDGET_NOT_FOUND",
      "the project has no budget",
      "P0002",
    ),
    forbidden: fail(
      "PROJECT_BUDGET_FORBIDDEN",
      "not allowed to manage project budgets",
    ),
    service: SERVICE_CALLER,
  })}`;

  return `
-- Sets how a project is billed: attrs is { method (fixed_price,
-- time_and_materials, hours_card, subscription or per_phase), hoursCardId, fee
-- (minor units), interval (monthly, quarterly or yearly), startsOn, endsOn }.
-- phases, for per_phase, replaces the phase fees: [{ label, amount }]. Needs
-- project_budgets.manage.
create or replace function ${fn("save_project_billing_method")}(tenant ${ctx.idType}, project_id uuid, attrs jsonb, phases jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(save_project_billing_method.attrs, '{}'::jsonb);
  v_budget ${budgets}%rowtype;
  v_row ${methods}%rowtype;
  v_phase jsonb;
  v_position integer := 0;
begin
  ${loadRecordUnguarded(`select * into v_budget from ${budgets} x where x.${b("project")} = save_project_billing_method.project_id and x.${b("tenant")} = save_project_billing_method.tenant;`, fail("PROJECT_BUDGET_NOT_FOUND", "the project has no budget", "P0002"), "guard in function")}${manageGuard("v_budget")}
  if save_project_billing_method.phases is not null and jsonb_typeof(save_project_billing_method.phases) <> 'array' then
    ${fail("PROJECT_BILLING_INVALID", "phases must be a list", "22023")}
  end if;
  begin
    insert into ${methods} (${m("budget")}, ${m("tenant")}, ${m("method")}, ${m("card")}, ${m("fee")}, ${m("interval")}, ${m("startsOn")}, ${m("endsOn")})
    values (v_budget.${b("id")}, v_budget.${b("tenant")}, v_a ->> 'method', (v_a ->> 'hoursCardId')::uuid, (v_a ->> 'fee')::bigint, v_a ->> 'interval', (v_a ->> 'startsOn')::date, (v_a ->> 'endsOn')::date)
    on conflict (${m("budget")}) do update set ${m("method")} = excluded.${m("method")}, ${m("card")} = excluded.${m("card")}, ${m("fee")} = excluded.${m("fee")},
      ${m("interval")} = excluded.${m("interval")}, ${m("startsOn")} = excluded.${m("startsOn")}, ${m("endsOn")} = excluded.${m("endsOn")}, ${m("updatedAt")} = now()
    returning * into v_row;
    if save_project_billing_method.phases is not null then
      if exists (select 1 from ${phases} y where y.${f("budget")} = v_budget.${b("id")} and y.${f("billedAt")} is not null) then
        ${conflict("PROJECT_PHASE_BILLED", "a billed phase cannot be replaced")}
      end if;
      delete from ${phases} y where y.${f("budget")} = v_budget.${b("id")};
      for v_phase in select value from jsonb_array_elements(save_project_billing_method.phases) loop
        insert into ${phases} (${f("tenant")}, ${f("budget")}, ${f("position")}, ${f("label")}, ${f("amount")})
        values (v_budget.${b("tenant")}, v_budget.${b("id")}, v_position, coalesce(v_phase ->> 'label', ''), (v_phase ->> 'amount')::bigint);
        v_position := v_position + 1;
      end loop;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or foreign_key_violation then
    ${fail("PROJECT_BILLING_INVALID", "the method is incomplete: subscription needs a fee, interval and start, hours_card needs a known card, and phases need a label and an amount", "22023")}
  end;
  return ${methodJson("v_row", "v_budget")};
end;
$$;
${userGrant(`${fn("save_project_billing_method")}(${ctx.idType}, uuid, jsonb, jsonb)`)}

-- A project's billing method with its phase fees, or null when none is set.
create or replace function ${fn("get_project_billing_method")}(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget ${budgets}%rowtype;
  v_row ${methods}%rowtype;
begin${budgetOf("get_project_billing_method.project_id", "v_budget")}
  ${loadRecordUnguarded(`select * into v_row from ${methods} x where x.${m("budget")} = v_budget.${b("id")};`, `return null;`, "parent record")}
  return ${methodJson("v_row", "v_budget")};
end;
$$;
${userGrant(`${fn("get_project_billing_method")}(uuid)`)}

-- Marks a phase complete or billed: attrs is { complete, billed } as booleans.
-- Needs project_budgets.manage.
create or replace function ${fn("update_project_phase")}(phase_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a jsonb := coalesce(update_project_phase.attrs, '{}'::jsonb);
  v_row ${phases}%rowtype;
begin
  select * into v_row from ${phases} x where x.${f("id")} = update_project_phase.phase_id;
  if not found or not ${can(`v_row.${f("tenant")}`, read)} then
    ${fail("PROJECT_PHASE_NOT_FOUND", "no such phase you can read", "P0002")}
  end if;
  if not ${can(`v_row.${f("tenant")}`, manage)} then
    ${fail("PROJECT_BUDGET_FORBIDDEN", "not allowed to manage project budgets")}
  end if;
  begin
    update ${phases} x set
      ${f("completedAt")} = case when v_a ? 'complete' then (case when (v_a ->> 'complete')::boolean then coalesce(x.${f("completedAt")}, now()) end) else x.${f("completedAt")} end,
      ${f("billedAt")} = case when v_a ? 'billed' then (case when (v_a ->> 'billed')::boolean then coalesce(x.${f("billedAt")}, now()) end) else x.${f("billedAt")} end
    where x.${f("id")} = v_row.${f("id")} returning * into v_row;
  exception when check_violation or invalid_text_representation then
    ${fail("PROJECT_PHASE_INVALID", "a phase must be complete before it is billed", "22023")}
  end;
  return jsonb_build_object('id', v_row.${f("id")}, 'budgetId', v_row.${f("budget")}, 'label', v_row.${f("label")}, 'amount', v_row.${f("amount")}::text, 'completedAt', v_row.${f("completedAt")}, 'billedAt', v_row.${f("billedAt")});
end;
$$;
${userGrant(`${fn("update_project_phase")}(uuid, jsonb)`)}

-- Starts a change order on a project's budget: attrs is { title, kind
-- (addition or reduction), hours, amount (minor units), reason }. It is a draft
-- until submitted. Needs project_budgets.manage.
create or replace function ${fn("create_change_order")}(tenant ${ctx.idType}, project_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_change_order.attrs, '{}'::jsonb);
  v_budget ${budgets}%rowtype;
  v_row ${changes}%rowtype;
begin
  ${loadRecordUnguarded(`select * into v_budget from ${budgets} x where x.${b("project")} = create_change_order.project_id and x.${b("tenant")} = create_change_order.tenant;`, fail("PROJECT_BUDGET_NOT_FOUND", "the project has no budget", "P0002"), "guard in function")}${manageGuard("v_budget")}
  perform pg_advisory_xact_lock(hashtextextended('change_order:' || v_budget.${b("id")}::text, 0));
  begin
    insert into ${changes} (${c("tenant")}, ${c("budget")}, ${c("number")}, ${c("title")}, ${c("kind")}, ${c("hours")}, ${c("amount")}, ${c("reason")}, ${c("createdBy")})
    values (v_budget.${b("tenant")}, v_budget.${b("id")},
      coalesce((select max(y.${c("number")}) from ${changes} y where y.${c("budget")} = v_budget.${b("id")}), 0) + 1,
      coalesce(v_a ->> 'title', ''), v_a ->> 'kind', coalesce((v_a ->> 'hours')::numeric, 0), coalesce((v_a ->> 'amount')::bigint, 0), v_a ->> 'reason', auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    ${fail("BUDGET_CHANGE_ORDER_INVALID", "a change order has a title, a kind of addition or reduction and hours or an amount above zero", "22023")}
  end;
  ${changeRecord("change_order.created", "v_row", "'started a change order'")}
  return ${changeJson("v_row")};
end;
$$;
${userGrant(`${fn("create_change_order")}(${ctx.idType}, uuid, jsonb)`)}

-- Moves a change order along: action is submit (draft to submitted), withdraw
-- (a draft or submitted one), approve or reject (a submitted one). An approved
-- change moves the budget; a decided one is final. Needs project_budgets.manage.
create or replace function ${fn("decide_change_order")}(change_id uuid, action text, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${changes}%rowtype;
  v_to text;
begin
  select * into v_row from ${changes} x where x.${c("id")} = decide_change_order.change_id for update;
  if not found or not ${can(`v_row.${c("tenant")}`, read)} then
    ${fail("BUDGET_CHANGE_ORDER_NOT_FOUND", "no such change order you can read", "P0002")}
  end if;
  if not ${can(`v_row.${c("tenant")}`, manage)} then
    ${fail("PROJECT_BUDGET_FORBIDDEN", "not allowed to manage project budgets")}
  end if;
  select k.t into v_to from (values
    ('submit', 'draft', 'submitted'), ('approve', 'submitted', 'approved'), ('reject', 'submitted', 'rejected'),
    ('withdraw', 'draft', 'withdrawn'), ('withdraw', 'submitted', 'withdrawn')) as k(a, f, t)
  where k.a = decide_change_order.action and k.f = v_row.${c("status")};
  if v_to is null then
    if decide_change_order.action not in ('submit', 'approve', 'reject', 'withdraw') then
      ${fail("BUDGET_CHANGE_ORDER_INVALID", "action is submit, approve, reject or withdraw", "22023")}
    end if;
    ${conflict("BUDGET_CHANGE_ORDER_STATE", "the change order is not in a state that action applies to")}
  end if;
  update ${changes} x set ${c("status")} = v_to,
    ${c("submittedAt")} = case when v_to = 'submitted' then now() else x.${c("submittedAt")} end,
    ${c("decidedBy")} = case when v_to in ('approved', 'rejected') then auth.uid() else x.${c("decidedBy")} end,
    ${c("decidedAt")} = case when v_to in ('approved', 'rejected') then now() else x.${c("decidedAt")} end,
    ${c("decisionNote")} = case when v_to in ('approved', 'rejected') then decide_change_order.note else x.${c("decisionNote")} end
  where x.${c("id")} = v_row.${c("id")} returning * into v_row;
  ${changeRecord("change_order.submitted", "v_row", "'submitted a change order'").replace(/^/, `if v_to = 'submitted' then\n    `)}
  elsif v_to = 'approved' then
    ${changeRecord("change_order.approved", "v_row", "'approved a change order'")}
  elsif v_to = 'rejected' then
    ${changeRecord("change_order.rejected", "v_row", "'rejected a change order'")}
  end if;
  return ${changeJson("v_row")};
end;
$$;
${userGrant(`${fn("decide_change_order")}(uuid, text, text)`)}

-- The change orders of a project's budget, oldest first. status narrows them.
create or replace function ${fn("list_change_orders")}(project_id uuid, status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget ${budgets}%rowtype;
begin${budgetOf("list_change_orders.project_id", "v_budget")}
  return (
    select coalesce(jsonb_agg(${changeJson("q")} order by q.${c("number")}), '[]'::jsonb)
    from ${changes} q
    where q.${c("budget")} = v_budget.${b("id")} and (list_change_orders.status is null or q.${c("status")} = list_change_orders.status)
  );
end;
$$;
${userGrant(`${fn("list_change_orders")}(uuid, text)`)}
`;
}
