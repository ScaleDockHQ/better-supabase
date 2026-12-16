import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { percentToBpsStep, RUN_DEFERRED_TRIGGERS } from "../codes.ts";
import { statesCheck } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { guarded } from "../rename-sql.ts";
import { conflict, fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { subjectTenant } from "../subject-check-sql.ts";
import { BILLABLE_TIME_MACHINES } from "./billable-time-machines.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";
import { projectType, taskType } from "./tasks.ts";

/** What a charge rule bills. Time stays with `invoice_from_time`. */
const CHARGE_KINDS = ["fixed_fee", "expense", "purchase"] as const;

/** What makes a rule generate a charge. */
const CHARGE_TRIGGERS = ["completion", "date", "percent", "source"] as const;

/** How often a date rule repeats. */
const CHARGE_RECURRENCES = ["monthly", "quarterly", "yearly"] as const;

const list = (values: readonly string[]): string =>
  values.map((value) => sqlString(value)).join(", ");

/** Whether the tasks block's items can fire a completion trigger. */
const watchesTasks = (ctx: BlockSqlContext): boolean =>
  ctx.manages &&
  ctx.installed("tasks") &&
  ctx.of("tasks").has("items", "closedAt");

/** The tables of the charge queue; empty when the module does not manage them. */
export function chargeTablesSql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const invoices = ctx.of("invoices");
  const rules = ctx.table("chargeRules");
  const charges = ctx.table("charges");
  const q = (column: string): string => ctx.col("chargeRules", column);
  const c = (column: string): string => ctx.col("charges", column);
  const read = ctx.permission("read", moduleOperations("billable-time").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  // The charge triggers insert on conflict on the rule and trigger key; the
  // app's table needs an index for it.
  const chargeKeyIndex = ctx.owns("charges")
    ? ""
    : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("charges").name}_${ctx.colName("charges", "rule")}_${ctx.colName("charges", "triggerKey")}_key`)} on ${charges} (${c("rule")}, ${c("triggerKey")});\n`;

  return `
-- What to bill and when: a fixed fee on a record's completion, a date or a
-- percent complete, or a cost passed through with a markup.
create table if not exists ${rules} (
  ${q("id")} uuid primary key default gen_random_uuid(),
  ${q("tenant")} ${ctx.idType} not null,
  ${q("name")} text not null check (length(${q("name")}) between 1 and 200),
  ${q("kind")} text not null check (${q("kind")} in (${list(CHARGE_KINDS)})),
  ${q("trigger")} text not null check (${q("trigger")} in (${list(CHARGE_TRIGGERS)})),
  ${q("subjectType")} text,
  ${q("subjectId")} text,
  ${q("refType")} text,
  ${q("refId")} text,
  ${q("dueOn")} date,
  ${q("recurrence")} text check (${q("recurrence")} in (${list(CHARGE_RECURRENCES)})),
  -- Basis points of completion that fire a percent rule: 5000 is 50 percent.
  ${q("thresholdBps")} integer check (${q("thresholdBps")} between 1 and 10000),
  -- Minor units of a fixed fee.
  ${q("amount")} bigint check (${q("amount")} >= 0),
  ${q("currency")} char(3) check (${q("currency")} ~ '^[A-Z]{3}$'),
  -- Basis points added to a passed-through cost: 1500 is 15 percent.
  ${q("markupBps")} integer check (${q("markupBps")} >= 0),
  ${q("description")} text,
  ${q("active")} boolean not null default true,
  ${q("createdBy")} uuid,
  ${q("createdAt")} timestamptz not null default now(),
  check ((${q("subjectType")} is null) = (${q("subjectId")} is null)),
  check ((${q("refType")} is null) = (${q("refId")} is null)),
  check (${q("recurrence")} is null or ${q("trigger")} = 'date'),
  check (${q("kind")} <> 'fixed_fee' or (${q("amount")} is not null and ${q("currency")} is not null and ${q("trigger")} <> 'source')),
  check (${q("kind")} = 'fixed_fee' or (${q("trigger")} = 'source' and ${q("markupBps")} is not null)),
  check (${q("trigger")} not in ('completion', 'percent') or ${q("refType")} is not null),
  check (${q("trigger")} <> 'percent' or ${q("thresholdBps")} is not null),
  check (${q("trigger")} <> 'date' or ${q("dueOn")} is not null)
);
create index if not exists ${index("chargeRules", "tenant_idx")} on ${rules} (${q("tenant")}, ${q("trigger")}) where ${q("active")};
${lockModuleTable(ctx, "chargeRules", { read: true })}
drop policy if exists ${index("chargeRules", "read")} on ${rules};
${renderPolicy(makePolicy({ table: rules, name: index("chargeRules", "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(q("tenant"), read) }), { target: rules })}

-- The pending-charge queue. One charge per rule and trigger key, so a trigger
-- that fires twice bills once.
create table if not exists ${charges} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("rule")} uuid not null references ${rules} (${q("id")}) on delete restrict,
  ${c("kind")} text not null,
  ${c("triggerKey")} text not null,
  ${c("subjectType")} text,
  ${c("subjectId")} text,
  ${c("sourceType")} text,
  ${c("sourceId")} text,
  -- The member who logged the cost; they can't approve its charge.
  ${c("sourceUser")} uuid,
  ${c("amount")} bigint not null check (${c("amount")} >= 0),
  ${c("cost")} bigint check (${c("cost")} >= 0),
  ${c("currency")} char(3) not null check (${c("currency")} ~ '^[A-Z]{3}$'),
  ${c("description")} text not null,
  ${c("status")} text not null default 'pending' check (${statesCheck(ctx, BILLABLE_TIME_MACHINES, "charges")}),
  ${c("invoice")} uuid references ${invoices.table("invoices")} (${invoices.col("invoices", "id")}) on delete set null,
  ${c("approvedBy")} uuid,
  ${c("approvedAt")} timestamptz,
  ${c("createdAt")} timestamptz not null default now(),
  unique (${c("rule")}, ${c("triggerKey")}),
  check ((${c("sourceType")} is null) = (${c("sourceId")} is null)),
  check (${c("status")} <> 'invoiced' or ${c("invoice")} is not null)
);
${chargeKeyIndex}create index if not exists ${index("charges", "queue_idx")} on ${charges} (${c("tenant")}, ${c("status")}, ${c("subjectType")}, ${c("subjectId")});
create index if not exists ${index("charges", "invoice_idx")} on ${charges} (${c("invoice")}) where ${c("invoice")} is not null;
${lockModuleTable(ctx, "charges", { read: true })}
drop policy if exists ${index("charges", "read")} on ${charges};
${renderPolicy(makePolicy({ table: charges, name: index("charges", "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(c("tenant"), read) }), { target: charges })}
`;
}

/** The charge functions, their triggers and the invoice release. */
export function chargeFunctionsSql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const invoices = ctx.of("invoices");
  const rules = ctx.table("chargeRules");
  const charges = ctx.table("charges");
  const q = (column: string): string => ctx.col("chargeRules", column);
  const c = (column: string): string => ctx.col("charges", column);
  const iv = (column: string): string => invoices.col("invoices", column);
  const fn = (name: string): string => ctx.fn(name);
  const ops = moduleOperations("billable-time");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const approve = ctx.permission("approve", ops.approve);
  const invoice = ctx.permission("invoice", ops.invoice);

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const ruleJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${q("id")}, 'organizationId', ${row}.${q("tenant")}, 'name', ${row}.${q("name")}, 'kind', ${row}.${q("kind")}, 'trigger', ${row}.${q("trigger")}, 'subjectType', ${row}.${q("subjectType")}, 'subjectId', ${row}.${q("subjectId")}, 'refType', ${row}.${q("refType")}, 'refId', ${row}.${q("refId")}, 'dueOn', ${row}.${q("dueOn")}, 'recurrence', ${row}.${q("recurrence")}, 'thresholdBps', ${row}.${q("thresholdBps")}, 'amount', ${row}.${q("amount")}::text, 'currency', ${row}.${q("currency")}, 'markupBps', ${row}.${q("markupBps")}, 'description', ${row}.${q("description")}, 'active', ${row}.${q("active")}, 'createdBy', ${row}.${q("createdBy")}, 'createdAt', ${row}.${q("createdAt")})`;

  const chargeJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'ruleId', ${row}.${c("rule")}, 'kind', ${row}.${c("kind")}, 'triggerKey', ${row}.${c("triggerKey")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'sourceType', ${row}.${c("sourceType")}, 'sourceId', ${row}.${c("sourceId")}, 'amount', ${row}.${c("amount")}::text, 'cost', ${row}.${c("cost")}::text, 'currency', ${row}.${c("currency")}, 'description', ${row}.${c("description")}, 'status', ${row}.${c("status")}, 'invoiceId', ${row}.${c("invoice")}, 'approvedBy', ${row}.${c("approvedBy")}, 'approvedAt', ${row}.${c("approvedAt")}, 'createdAt', ${row}.${c("createdAt")})`;

  const eventPayload = (row: string): string =>
    `jsonb_build_object('organizationId', ${row}.${c("tenant")}, 'chargeId', ${row}.${c("id")}, 'ruleId', ${row}.${c("rule")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'amount', ${row}.${c("amount")}::text, 'currency', ${row}.${c("currency")}, 'invoiceId', ${row}.${c("invoice")})`;

  const record = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: eventPayload(row),
      subject: `'charges/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}::text`,
      audit: {
        category: "billing",
        targetType: "billing_charge",
        recordId: `${row}.${c("id")}::text`,
        summary,
      },
    });

  const ids = (value: string): string =>
    `(select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(${value}) x)`;

  const subjectCheck = (
    type: string,
    id: string,
    tenant: string,
    code: string,
  ): string => `if ${type} is not null and not coalesce(${subjectTenant(ctx, type, id)} = (${tenant})::text and ${ctx.of("subjects").fn("can_subject")}(${type}, ${id}, 'read'), false) then
    ${fail(code, "the record is unknown or not in this organization", "22023")}
  end if;`;

  const pick = `select x.${c("id")} as id, x.${c("currency")} as currency, x.${c("amount")} as amount, x.${c("description")} as description, x.${c("createdAt")} as at
    from ${charges} x
    where x.${c("tenant")} = invoice_charges.tenant and x.${c("status")} = 'approved'
      and (v_scope -> 'subject' is null or (x.${c("subjectType")} = v_scope -> 'subject' ->> 'type' and x.${c("subjectId")} = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x.${c("id")}::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))`;

  const tasks = watchesTasks(ctx) ? ctx.of("tasks") : undefined;
  const w = (column: string): string => tasks?.col("items", column) ?? "";
  const p = (column: string): string => tasks?.col("projects", column) ?? "";

  const watchProjects =
    tasks !== undefined &&
    tasks.hasTable("projects") &&
    tasks.has("projects", "completedAt");

  const watchSql =
    tasks === undefined
      ? ""
      : `
-- A task that completes fires its completion rules, once: the key is the same
-- when the task is reopened and completed again.
create or replace function ${fn("charge_task_completed")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if ${tasks.is("items", "state", `new.${w("state")}`, ["completed"])} then
    perform ${fn("generate_charges")}(new.${w("tenant")}, 'completion', ${sqlString(taskType(tasks))}, new.${w("id")}::text);
  end if;
  return null;
end;
$$;
revoke execute on function ${fn("charge_task_completed")}() from public, anon, authenticated;
drop trigger if exists bsb_charge_task_completed on ${tasks.table("items")};
create trigger bsb_charge_task_completed
  after update on ${tasks.table("items")}
  for each row when (old.${w("closedAt")} is null and new.${w("closedAt")} is not null)
  execute function ${fn("charge_task_completed")}();
${
  watchProjects
    ? `
create or replace function ${fn("charge_project_completed")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform ${fn("generate_charges")}(new.${p("tenant")}, 'completion', ${sqlString(projectType(tasks))}, new.${p("id")}::text);
  return null;
end;
$$;
revoke execute on function ${fn("charge_project_completed")}() from public, anon, authenticated;
drop trigger if exists bsb_charge_project_completed on ${tasks.table("projects")};
create trigger bsb_charge_project_completed
  after update on ${tasks.table("projects")}
  for each row when (old.${p("completedAt")} is null and new.${p("completedAt")} is not null)
  execute function ${fn("charge_project_completed")}();
`
    : ""
}`;

  return `
-- Creates the pending charges of every active rule a trigger matches. Safe to
-- call again: one charge per rule and trigger key. trigger is completion (a
-- record completed), percent (a record reached threshold_bps), date (the day
-- p_day) or source (a cost on a record, with kind expense or purchase).
-- Internal: the triggers and fire_charges call it after their own check.
create or replace function ${fn("generate_charges")}(tenant ${ctx.idType}, trigger text, ref_type text default null, ref_id text default null, threshold_bps integer default null, day date default null, kind text default null, subject_type text default null, subject_id text default null, cost_amount bigint default null, cost_currency text default null, source_user uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ids uuid[] := '{}';
  v_got uuid[];
  v_row ${charges}%rowtype;
begin
  if generate_charges.trigger = 'completion' then
    with made as (
      insert into ${charges} (${c("tenant")}, ${c("rule")}, ${c("kind")}, ${c("triggerKey")}, ${c("subjectType")}, ${c("subjectId")}, ${c("sourceType")}, ${c("sourceId")}, ${c("amount")}, ${c("currency")}, ${c("description")})
      select r.${q("tenant")}, r.${q("id")}, r.${q("kind")}, 'completion:' || r.${q("refType")} || ':' || r.${q("refId")},
        coalesce(r.${q("subjectType")}, r.${q("refType")}), coalesce(r.${q("subjectId")}, r.${q("refId")}), r.${q("refType")}, r.${q("refId")},
        r.${q("amount")}, r.${q("currency")}, coalesce(r.${q("description")}, r.${q("name")})
      from ${rules} r
      where r.${q("tenant")} = generate_charges.tenant and r.${q("active")} and r.${q("trigger")} = 'completion'
        and r.${q("refType")} = generate_charges.ref_type and r.${q("refId")} = generate_charges.ref_id
      on conflict (${c("rule")}, ${c("triggerKey")}) do nothing
      returning ${c("id")})
    select coalesce(array_agg(m.${c("id")}), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'percent' then
    with made as (
      insert into ${charges} (${c("tenant")}, ${c("rule")}, ${c("kind")}, ${c("triggerKey")}, ${c("subjectType")}, ${c("subjectId")}, ${c("sourceType")}, ${c("sourceId")}, ${c("amount")}, ${c("currency")}, ${c("description")})
      select r.${q("tenant")}, r.${q("id")}, r.${q("kind")}, 'percent:' || r.${q("refType")} || ':' || r.${q("refId")} || ':' || r.${q("thresholdBps")}::text,
        coalesce(r.${q("subjectType")}, r.${q("refType")}), coalesce(r.${q("subjectId")}, r.${q("refId")}), r.${q("refType")}, r.${q("refId")},
        r.${q("amount")}, r.${q("currency")}, coalesce(r.${q("description")}, r.${q("name")})
      from ${rules} r
      where r.${q("tenant")} = generate_charges.tenant and r.${q("active")} and r.${q("trigger")} = 'percent'
        and r.${q("refType")} = generate_charges.ref_type and r.${q("refId")} = generate_charges.ref_id
        and r.${q("thresholdBps")} <= generate_charges.threshold_bps
      on conflict (${c("rule")}, ${c("triggerKey")}) do nothing
      returning ${c("id")})
    select coalesce(array_agg(m.${c("id")}), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'date' then
    -- Every occurrence up to the day, so a missed tick catches up.
    with made as (
      insert into ${charges} (${c("tenant")}, ${c("rule")}, ${c("kind")}, ${c("triggerKey")}, ${c("subjectType")}, ${c("subjectId")}, ${c("amount")}, ${c("currency")}, ${c("description")})
      select r.${q("tenant")}, r.${q("id")}, r.${q("kind")}, 'date:' || o.occurs::date::text,
        r.${q("subjectType")}, r.${q("subjectId")}, r.${q("amount")}, r.${q("currency")}, coalesce(r.${q("description")}, r.${q("name")})
      from ${rules} r
      cross join lateral generate_series(r.${q("dueOn")}::timestamp,
        case when r.${q("recurrence")} is null then r.${q("dueOn")}::timestamp else generate_charges.day::timestamp end,
        case r.${q("recurrence")} when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' when 'yearly' then interval '1 year' else interval '1 day' end) o(occurs)
      where r.${q("tenant")} = generate_charges.tenant and r.${q("active")} and r.${q("trigger")} = 'date'
        and o.occurs::date <= generate_charges.day
      on conflict (${c("rule")}, ${c("triggerKey")}) do nothing
      returning ${c("id")})
    select coalesce(array_agg(m.${c("id")}), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'source' then
    with made as (
      insert into ${charges} (${c("tenant")}, ${c("rule")}, ${c("kind")}, ${c("triggerKey")}, ${c("subjectType")}, ${c("subjectId")}, ${c("sourceType")}, ${c("sourceId")}, ${c("sourceUser")}, ${c("amount")}, ${c("cost")}, ${c("currency")}, ${c("description")})
      select r.${q("tenant")}, r.${q("id")}, r.${q("kind")}, 'source:' || generate_charges.ref_type || ':' || generate_charges.ref_id,
        generate_charges.subject_type, generate_charges.subject_id, generate_charges.ref_type, generate_charges.ref_id, generate_charges.source_user,
        round(generate_charges.cost_amount * (10000 + r.${q("markupBps")}) / 10000.0)::bigint, generate_charges.cost_amount, generate_charges.cost_currency,
        coalesce(r.${q("description")}, r.${q("name")})
      from ${rules} r
      where r.${q("tenant")} = generate_charges.tenant and r.${q("active")} and r.${q("trigger")} = 'source'
        and r.${q("kind")} = generate_charges.kind
        and (r.${q("subjectType")} is null or (r.${q("subjectType")} = generate_charges.subject_type and r.${q("subjectId")} = generate_charges.subject_id))
      on conflict (${c("rule")}, ${c("triggerKey")}) do nothing
      returning ${c("id")})
    select coalesce(array_agg(m.${c("id")}), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  end if;
  return (select coalesce(jsonb_agg(${chargeJson("x")} order by x.${c("createdAt")}, x.${c("id")}), '[]'::jsonb) from ${charges} x where x.${c("id")} = any(v_ids));
end;
$$;
revoke execute on function ${fn("generate_charges")}(${ctx.idType}, text, text, text, integer, date, text, text, text, bigint, text, uuid) from public, anon, authenticated;
${watchSql}
-- Fires the rules a trigger matches by hand or from an event: attrs is
-- { trigger, refType, refId, thresholdBps, day, kind, subjectType, subjectId,
-- costAmount, costCurrency, userId }. Returns the charges it created, none when
-- every charge already exists. Needs billable_time.manage.
create or replace function ${fn("fire_charges")}(tenant ${ctx.idType}, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trigger text := fire_charges.attrs ->> 'trigger';
  v_kind text := fire_charges.attrs ->> 'kind';
  v_cost bigint;
  v_threshold integer;
  v_day date;
begin
  if not ${can("fire_charges.tenant", manage)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to fire charge rules")}
  end if;
  if v_trigger is null or v_trigger not in (${list(CHARGE_TRIGGERS)}) then
    ${fail("CHARGE_INVALID", "trigger is completion, date, percent or source", "22023")}
  end if;
  if v_trigger in ('completion', 'percent', 'source') and (fire_charges.attrs ->> 'refType' is null or fire_charges.attrs ->> 'refId' is null) then
    ${fail("CHARGE_INVALID", "name refType and refId", "22023")}
  end if;
  if v_trigger = 'percent' then
    v_threshold := (fire_charges.attrs ->> 'thresholdBps')::integer;
    if v_threshold is null or v_threshold not between 1 and 10000 then
      ${fail("CHARGE_INVALID", "thresholdBps is between 1 and 10000", "22023")}
    end if;
  end if;
  if v_trigger = 'source' then
    v_cost := (fire_charges.attrs ->> 'costAmount')::bigint;
    if v_kind is null or v_kind not in ('expense', 'purchase') or v_cost is null or v_cost < 0
      or fire_charges.attrs ->> 'costCurrency' is null or fire_charges.attrs ->> 'costCurrency' !~ '^[A-Z]{3}$' then
      ${fail("CHARGE_INVALID", "a source needs kind expense or purchase, costAmount and costCurrency", "22023")}
    end if;
  end if;
  if v_trigger = 'date' then
    v_day := coalesce((fire_charges.attrs ->> 'day')::date, current_date);
  end if;
  return ${fn("generate_charges")}(fire_charges.tenant, v_trigger, fire_charges.attrs ->> 'refType', fire_charges.attrs ->> 'refId', v_threshold, v_day,
    v_kind, fire_charges.attrs ->> 'subjectType', fire_charges.attrs ->> 'subjectId', v_cost, fire_charges.attrs ->> 'costCurrency',
    coalesce((fire_charges.attrs ->> 'userId')::uuid, auth.uid()));
end;
$$;
${userGrant(`${fn("fire_charges")}(${ctx.idType}, jsonb)`)}

-- Creates a charge rule, or changes the one rule_id names. Needs
-- billable_time.manage.
create or replace function ${fn("save_charge_rule")}(tenant ${ctx.idType}, attrs jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_old ${rules}%rowtype;
  v_row ${rules}%rowtype;
  v_a jsonb := coalesce(save_charge_rule.attrs, '{}'::jsonb);
  v_kind text;
  v_trigger text;
  v_subject_type text;
  v_subject_id text;
  v_ref_type text;
  v_ref_id text;
begin
  if not ${can("save_charge_rule.tenant", manage)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to change charge rules")}
  end if;
  if save_charge_rule.rule_id is not null then
    ${loadRecordUnguarded(`select * into v_old from ${rules} x where x.${q("id")} = save_charge_rule.rule_id and x.${q("tenant")} = save_charge_rule.tenant;`, fail("CHARGE_RULE_NOT_FOUND", "no such charge rule", "P0002"), "organization argument", 4)}
  end if;
  v_kind := coalesce(v_a ->> 'kind', v_old.${q("kind")});
  v_trigger := coalesce(v_a ->> 'trigger', v_old.${q("trigger")});
  v_subject_type := case when v_a ? 'subjectType' then v_a ->> 'subjectType' else v_old.${q("subjectType")} end;
  v_subject_id := case when v_a ? 'subjectId' then v_a ->> 'subjectId' else v_old.${q("subjectId")} end;
  v_ref_type := case when v_a ? 'refType' then v_a ->> 'refType' else v_old.${q("refType")} end;
  v_ref_id := case when v_a ? 'refId' then v_a ->> 'refId' else v_old.${q("refId")} end;
  ${subjectCheck("v_subject_type", "v_subject_id", "save_charge_rule.tenant", "CHARGE_SUBJECT_INVALID")}
  ${subjectCheck("v_ref_type", "v_ref_id", "save_charge_rule.tenant", "CHARGE_SUBJECT_INVALID")}
  begin
    if save_charge_rule.rule_id is null then
      insert into ${rules} (${q("tenant")}, ${q("name")}, ${q("kind")}, ${q("trigger")}, ${q("subjectType")}, ${q("subjectId")}, ${q("refType")}, ${q("refId")}, ${q("dueOn")}, ${q("recurrence")}, ${q("thresholdBps")}, ${q("amount")}, ${q("currency")}, ${q("markupBps")}, ${q("description")}, ${q("active")}, ${q("createdBy")})
      values (save_charge_rule.tenant, v_a ->> 'name', v_kind, v_trigger, v_subject_type, v_subject_id, v_ref_type, v_ref_id,
        (v_a ->> 'dueOn')::date, v_a ->> 'recurrence', (v_a ->> 'thresholdBps')::integer, (v_a ->> 'amount')::bigint, upper(v_a ->> 'currency'),
        case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, 0) end,
        v_a ->> 'description', coalesce((v_a ->> 'active')::boolean, true), auth.uid())
      returning * into v_row;
    else
      update ${rules} x set ${q("name")} = coalesce(v_a ->> 'name', x.${q("name")}), ${q("kind")} = v_kind, ${q("trigger")} = v_trigger,
        ${q("subjectType")} = v_subject_type, ${q("subjectId")} = v_subject_id, ${q("refType")} = v_ref_type, ${q("refId")} = v_ref_id,
        ${q("dueOn")} = coalesce((v_a ->> 'dueOn')::date, x.${q("dueOn")}), ${q("recurrence")} = case when v_a ? 'recurrence' then v_a ->> 'recurrence' else x.${q("recurrence")} end,
        ${q("thresholdBps")} = coalesce((v_a ->> 'thresholdBps')::integer, x.${q("thresholdBps")}), ${q("amount")} = coalesce((v_a ->> 'amount')::bigint, x.${q("amount")}),
        ${q("currency")} = coalesce(upper(v_a ->> 'currency'), x.${q("currency")}), ${q("markupBps")} = case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, x.${q("markupBps")}, 0) end,
        ${q("description")} = case when v_a ? 'description' then v_a ->> 'description' else x.${q("description")} end, ${q("active")} = coalesce((v_a ->> 'active')::boolean, x.${q("active")})
      where x.${q("id")} = save_charge_rule.rule_id
      returning * into v_row;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    ${fail("CHARGE_RULE_INVALID", "the rule is incomplete: a fixed fee needs an amount and currency and a trigger other than source, a pass-through needs trigger source, completion and percent need a record, percent a threshold in basis points, date a due day", "22023")}
  end;
  return ${ruleJson("v_row")};
end;
$$;
${userGrant(`${fn("save_charge_rule")}(${ctx.idType}, jsonb, uuid)`)}

-- Deletes a rule that has made no charge; turn a used rule off with
-- save_charge_rule instead. Needs billable_time.manage.
create or replace function ${fn("delete_charge_rule")}(rule_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${rules}%rowtype;
begin
  select * into v_row from ${rules} x where x.${q("id")} = delete_charge_rule.rule_id;
  if not found or not ${can(`v_row.${q("tenant")}`, manage)} then
    ${fail("CHARGE_RULE_NOT_FOUND", "no such charge rule you can change", "P0002")}
  end if;
  if exists (select 1 from ${charges} y where y.${c("rule")} = v_row.${q("id")}) then
    ${conflict("CHARGE_RULE_IN_USE", "the rule has made charges; turn it off instead")}
  end if;
  delete from ${rules} x where x.${q("id")} = v_row.${q("id")};
  return ${ruleJson("v_row")};
end;
$$;
${userGrant(`${fn("delete_charge_rule")}(uuid)`)}

-- The charge rules, newest first. Needs billable_time.read.
create or replace function ${fn("list_charge_rules")}(tenant ${ctx.idType}, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("list_charge_rules.tenant", read)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to read charge rules")}
  end if;
  return (
    select coalesce(jsonb_agg(${ruleJson("q")} order by q.${q("createdAt")} desc, q.${q("id")}), '[]'::jsonb)
    from (
      select * from ${rules} x
      where x.${q("tenant")} = list_charge_rules.tenant
        and (list_charge_rules.subject_type is null or (x.${q("subjectType")} = list_charge_rules.subject_type and x.${q("subjectId")} = list_charge_rules.subject_id))
      order by x.${q("createdAt")} desc, x.${q("id")}
      limit least(greatest(coalesce(list_charge_rules.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
${userGrant(`${fn("list_charge_rules")}(${ctx.idType}, text, text, integer)`)}

-- The charge queue, oldest first. status and a record narrow it. Needs
-- billable_time.read.
create or replace function ${fn("list_charges")}(tenant ${ctx.idType}, status text default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("list_charges.tenant", read)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to read charges")}
  end if;
  return (
    select coalesce(jsonb_agg(${chargeJson("q")} order by q.${c("createdAt")}, q.${c("id")}), '[]'::jsonb)
    from (
      select * from ${charges} x
      where x.${c("tenant")} = list_charges.tenant
        and (list_charges.status is null or x.${c("status")} = list_charges.status)
        and (list_charges.subject_type is null or (x.${c("subjectType")} = list_charges.subject_type and x.${c("subjectId")} = list_charges.subject_id))
      order by x.${c("createdAt")}, x.${c("id")}
      limit least(greatest(coalesce(list_charges.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
${userGrant(`${fn("list_charges")}(${ctx.idType}, text, text, text, integer)`)}

-- Approves pending charges for billing. Needs billable_time.approve, which
-- invoicing does not grant. A charge for a cost someone logged can't be
-- approved by that member. A charge that isn't pending fails the call.
create or replace function ${fn("approve_charges")}(tenant ${ctx.idType}, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := ${ids("approve_charges.charge_ids")};
  v_row ${charges}%rowtype;
  v_done uuid[] := '{}';
begin
  if not ${can("approve_charges.tenant", approve)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to approve charges")}
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    ${fail("CHARGE_INVALID", "name the charges to approve", "22023")}
  end if;
  if not ${SERVICE_CALLER} and exists (
    select 1 from ${charges} x where x.${c("id")} = any(v_ids) and x.${c("tenant")} = approve_charges.tenant and x.${c("sourceUser")} = auth.uid()
  ) then
    ${fail("CHARGE_SELF_APPROVAL", "a member can't approve the charge for a cost they logged")}
  end if;
  for v_row in
    update ${charges} x set ${c("status")} = 'approved', ${c("approvedBy")} = auth.uid(), ${c("approvedAt")} = now()
    where x.${c("id")} = any(v_ids) and x.${c("tenant")} = approve_charges.tenant and x.${c("status")} = 'pending'
    returning *
  loop
    v_done := v_done || v_row.${c("id")};
    ${record("billing_charge.approved", "v_row", "'approved a charge'")}
  end loop;
  if coalesce(array_length(v_done, 1), 0) <> cardinality(v_ids) then
    ${conflict("CHARGE_STATE", "some charges are unknown or not pending")}
  end if;
  return (select coalesce(jsonb_agg(${chargeJson("x")} order by x.${c("createdAt")}, x.${c("id")}), '[]'::jsonb) from ${charges} x where x.${c("id")} = any(v_done));
end;
$$;
${userGrant(`${fn("approve_charges")}(${ctx.idType}, jsonb)`)}

-- Voids pending or approved charges, which keeps them out of invoices. Needs
-- billable_time.manage.
create or replace function ${fn("void_charges")}(tenant ${ctx.idType}, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := ${ids("void_charges.charge_ids")};
  v_done uuid[];
begin
  if not ${can("void_charges.tenant", manage)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to void charges")}
  end if;
  with changed as (
    update ${charges} x set ${c("status")} = 'voided'
    where x.${c("id")} = any(v_ids) and x.${c("tenant")} = void_charges.tenant and x.${c("status")} in ('pending', 'approved')
    returning x.${c("id")})
  select coalesce(array_agg(y.${c("id")}), '{}') into v_done from changed y;
  if cardinality(v_done) <> cardinality(v_ids) then
    ${conflict("CHARGE_STATE", "some charges are unknown, invoiced or already voided")}
  end if;
  return (select coalesce(jsonb_agg(${chargeJson("x")} order by x.${c("createdAt")}, x.${c("id")}), '[]'::jsonb) from ${charges} x where x.${c("id")} = any(v_done));
end;
$$;
${userGrant(`${fn("void_charges")}(${ctx.idType}, jsonb)`)}

-- Bills the approved charges a scope selects on a new draft invoice, one line
-- per charge. scope: subject ({ type, id }) and chargeIds. attrs go to
-- create_invoice as for invoice_from_time. A deposit invoice made elsewhere
-- creates no charge. Needs billable_time.invoice.
create or replace function ${fn("invoice_charges")}(tenant ${ctx.idType}, attrs jsonb, scope jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_charges.scope, '{}'::jsonb);
  v_currency text := upper(invoice_charges.attrs ->> 'currency');
  v_currencies text[];
  v_lines jsonb;
  v_ids uuid[];
  v_total bigint;
  v_invoice jsonb;
  v_row ${charges}%rowtype;
begin
  if not ${can("invoice_charges.tenant", invoice)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to invoice charges")}
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_charges.tenant::text, 0));
  select array_agg(distinct p.currency::text) into v_currencies from (${pick}) p;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      ${fail("BILLABLE_TIME_CURRENCIES", "the charges are in several currencies; name one", "22023")}
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', p.description, 'quantity', 1, 'unitAmount', p.amount::text) order by p.at, p.id), '[]'::jsonb),
    coalesce(array_agg(p.id), '{}'::uuid[]), coalesce(sum(p.amount), 0)::bigint
    into v_lines, v_ids, v_total
  from (${pick}) p where p.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    ${fail("CHARGE_EMPTY", "no approved charges match", "P0002")}
  end if;
  v_invoice := ${invoices.fn("create_invoice")}(invoice_charges.tenant,
    (coalesce(invoice_charges.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_charges.attrs ->> 'title'), ''), 'Charges')), v_lines);
  for v_row in
    update ${charges} x set ${c("status")} = 'invoiced', ${c("invoice")} = (v_invoice ->> 'id')::uuid
    where x.${c("id")} = any(v_ids)
    returning *
  loop
    ${record("billing_charge.invoiced", "v_row", "'invoiced a charge'")}
  end loop;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'chargeIds', to_jsonb(v_ids));
end;
$$;
${userGrant(`${fn("invoice_charges")}(${ctx.idType}, jsonb, jsonb)`)}

-- Voiding an invoice returns its charges to approved so they can be billed again.
create or replace function ${fn("billing_charge_release")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update ${charges} x set ${c("status")} = 'approved', ${c("invoice")} = null
  where x.${c("invoice")} = new.${iv("id")} and x.${c("status")} = 'invoiced';
  return new;
end;
$$;
revoke execute on function ${fn("billing_charge_release")}() from public, anon, authenticated;
drop trigger if exists ${ctx.trigger("billing_charge_release")} on ${invoices.table("invoices")};
create trigger ${ctx.trigger("billing_charge_release")}
  after update of ${iv("status")} on ${invoices.table("invoices")}
  for each row when (new.${iv("status")} = 'void' and old.${iv("status")} <> 'void')
  execute function ${fn("billing_charge_release")}();
`;
}

/**
 * Version 1 to 2: `percent numeric(5, 2)` becomes `threshold_bps`. The trigger
 * key of a charge holds the percentage, and one charge per rule and key is what
 * keeps a threshold from billing twice, so the stored keys are rewritten too.
 * The old `generate_charges` is there until this step drops it, which keeps a
 * second run from converting the keys again.
 */
export function thresholdBpsUpgrade(ctx: BlockSqlContext): string {
  const key = ctx.col("charges", "triggerKey");
  const generate = `${ctx.fn("generate_charges")}(${ctx.idType}, text, text, text, numeric, date, text, text, text, bigint, text, uuid)`;

  return [
    percentToBpsStep(ctx, {
      table: "chargeRules",
      was: "percent",
      column: "thresholdBps",
      checks: (column) => [
        `${column} between 1 and 10000`,
        `${ctx.col("chargeRules", "trigger")} <> 'percent' or ${column} is not null`,
      ],
    }),
    guarded(
      `to_regprocedure(${sqlString(generate)}) is not null`,
      `update ${ctx.table("charges")} set ${key} = regexp_replace(${key}, ':[0-9.]+$', '') || ':' || round(substring(${key} from ':([0-9.]+)$')::numeric * 100)::integer::text
where ${key} ~ '^percent:.*:[0-9]+([.][0-9]+)?$';
drop function ${generate};`,
    ),
    RUN_DEFERRED_TRIGGERS,
  ]
    .filter((statement) => statement !== "")
    .join("\n");
}
