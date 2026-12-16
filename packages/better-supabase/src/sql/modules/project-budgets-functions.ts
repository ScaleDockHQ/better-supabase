import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  conflict,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  SERVICE_CALLER,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { subjectsOption } from "../subjects.ts";
import { moduleOperations } from "./permissions-model.ts";
import { taskType, projectType } from "./tasks.ts";
import { entryEnded, entryLive, entrySubjects } from "./time-entries-owner.ts";

/** The keys the budget reads return next to the extra columns. */
export const PROJECT_BUDGET_RESERVED = ["fields", "lines"] as const;

function zoneOf(ctx: BlockSqlContext): string {
  const zone = ctx.of("time-entries").option("timeZone");

  return typeof zone === "string" && zone.length > 0 ? zone : "UTC";
}

/** The project budgets module's functions. */
export function projectBudgetFunctions(ctx: BlockSqlContext): string {
  const tasks = ctx.of("tasks");
  const time = ctx.of("time-entries");
  const billing = ctx.of("billable-time");
  const budgets = ctx.table("budgets");
  const lines = ctx.table("budgetLines");
  const b = (column: string): string => ctx.col("budgets", column);
  const l = (column: string): string => ctx.col("budgetLines", column);
  const p = (column: string): string => tasks.col("projects", column);
  const w = (column: string): string => tasks.col("items", column);
  const e = (column: string): string => time.col("entries", column);
  const r = (column: string): string => billing.col("rates", column);
  const d = (column: string): string => billing.col("billed", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const zone = sqlString(zoneOf(ctx));
  const ops = moduleOperations("project-budgets");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const extras = ctx.extraColumns("budgets", PROJECT_BUDGET_RESERVED);
  const extra = extraFieldsArg(extras);
  const { rowSubject } = entrySubjects(time, subjectsOption(time, ["column"]));
  const subject = rowSubject("x");

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const projectMissing = fail(
    "PROJECT_BUDGET_PROJECT_NOT_FOUND",
    "no such project you can read",
    "P0002",
  );

  const budgetMissing = fail(
    "PROJECT_BUDGET_NOT_FOUND",
    "the project has no budget",
    "P0002",
  );

  // The work items of a project count as time on the project.
  const items = tasks.has("items", "project")
    ? ` or (${subject.type} = ${sqlString(taskType(tasks))} and ${subject.id} in (
        select y.${w("id")}::text from ${tasks.table("items")} y where y.${w("project")} = v_project.${p("id")}
      ))`
    : "";

  /**
   * The finished time entries of v_project with what each cost at the rate
   * card, what it billed and what it would bill, as the CTE `spent`.
   */
  const spent = `spent as (
    select extract(epoch from ${entryEnded(time, "x")} - x.${e("startedAt")}) as seconds,
      x.${e("user")} as user_id, ${subject.type} as subject_type, ${subject.id} as subject_id,
      (x.${e("startedAt")} at time zone ${zone})::date as started_on, x.${e("billable")} as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x.${e("rate")}, card.rate) as rate, coalesce(x.${e("rateCurrency")}, card.currency) as rate_currency,
      (d.${d("entry")} is not null) as is_billed,
      d.${d("seconds")} as billed_seconds, d.${d("rate")} as billed_rate, d.${d("currency")}::text as billed_currency
    from ${time.table("entries")} x
    left join lateral (
      select c.${r("cost")} as cost, c.${r("rate")} as rate, c.${r("currency")}::text as currency
      from ${billing.table("rates")} c
      where c.${r("tenant")} = x.${e("tenant")}
        and (c.${r("user")} is null or c.${r("user")} = x.${e("user")})
        and (c.${r("subjectType")} is null or (c.${r("subjectType")} = ${subject.type} and c.${r("subjectId")} = ${subject.id}))
        and c.${r("effectiveFrom")} <= (x.${e("startedAt")} at time zone ${zone})::date
      order by (c.${r("subjectType")} is not null) desc, (c.${r("user")} is not null) desc, c.${r("effectiveFrom")} desc
      limit 1
    ) card on true
    left join ${billing.table("billed")} d on d.${d("entry")} = x.${e("id")}
    where x.${e("tenant")} = v_project.${p("tenant")}
      and ${entryEnded(time, "x")} is not null and ${entryLive(time, "x")}
      and ((${subject.type} = ${sqlString(projectType(tasks))} and ${subject.id} = v_project.${p("id")}::text)${items})
  )`;

  const budgetJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${b("id")}, 'organizationId', ${row}.${b("tenant")}, 'projectId', ${row}.${b("project")},
      'name', ${row}.${b("name")}, 'currency', ${row}.${b("currency")}, 'hoursBudget', ${row}.${b("hoursBudget")},
      'amountBudget', ${row}.${b("amountBudget")}::text, 'warnBps', ${row}.${b("warnBps")}, 'stopBps', ${row}.${b("stopBps")},
      'mode', ${row}.${b("mode")}, 'createdBy', ${row}.${b("createdBy")}, 'createdAt', ${row}.${b("createdAt")},
      'updatedAt', ${row}.${b("updatedAt")},
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y.${l("id")}, 'kind', y.${l("kind")}, 'label', y.${l("label")},
        'taskId', y.${l("task")}, 'userId', y.${l("user")}, 'hours', y.${l("hours")}, 'amount', y.${l("amount")}::text) order by y.${l("position")}), '[]'::jsonb)
        from ${lines} y where y.${l("budget")} = ${row}.${b("id")})${extraFieldsJson(row, extras)})`;

  const record = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${b("tenant")}, 'id', ${row}.${b("id")}, 'projectId', ${row}.${b("project")}, 'currency', ${row}.${b("currency")}, 'mode', ${row}.${b("mode")})`,
      subject: `'project-budgets/' || ${row}.${b("id")}::text`,
      tenant: `${row}.${b("tenant")}`,
      audit: {
        category: "billing",
        targetType: "project_budget",
        recordId: `${row}.${b("id")}::text`,
        targetLabel: `${row}.${b("name")}`,
        summary: `'${summary}'`,
      },
    });

  /** Loads the project row of `id` into v_project, or raises. */
  const projectGuard = (id: string, permission: string): string => `
  select * into v_project from ${tasks.table("projects")} x where x.${p("id")} = ${id};
  if not found or not ${can(`v_project.${p("tenant")}`, permission)} then
    ${projectMissing}
  end if;`;

  return `
-- Saves a project's budget, replacing the one it had. budget: { name,
-- currency, hoursBudget, amountBudget (minor units, text), warnBps, stopBps,
-- mode (ignore, warn or stop) }. lines: when given, replaces the budget's
-- lines: [{ kind (task or role), label, taskId or userId, hours, amount }].
${extra.drop(fn("save_project_budget"), `${idType}, uuid, jsonb, jsonb`)}
create or replace function ${fn("save_project_budget")}(tenant ${idType}, project_id uuid, budget jsonb, lines jsonb default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_project_budget.budget, '{}'::jsonb);
  v_project ${tasks.table("projects")}%rowtype;
  v_row ${budgets}%rowtype;
  v_existed boolean;
  v_line jsonb;
  v_position integer := 0;
begin
  if not ${can("save_project_budget.tenant", manage)} then
    ${fail("PROJECT_BUDGET_FORBIDDEN", "not allowed to manage project budgets")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_project from ${tasks.table("projects")} x
    where x.${p("id")} = save_project_budget.project_id and x.${p("tenant")} = save_project_budget.tenant;`,
    projectMissing,
    "organization argument",
  )}
  if coalesce(v_input ->> 'currency', '') !~ '^[A-Z]{3}$' then
    ${invalid("PROJECT_BUDGET_INVALID", "currency must be a three-letter currency code")}
  end if;
  if save_project_budget.lines is not null and jsonb_typeof(save_project_budget.lines) <> 'array' then
    ${invalid("PROJECT_BUDGET_INVALID", "lines must be a list")}
  end if;
  v_existed := exists (select 1 from ${budgets} x where x.${b("project")} = v_project.${p("id")});
  begin
    insert into ${budgets} (${b("tenant")}, ${b("project")}, ${b("name")}, ${b("currency")}, ${b("hoursBudget")}, ${b("amountBudget")},
      ${b("warnBps")}, ${b("stopBps")}, ${b("mode")}, ${b("createdBy")})
    values (v_project.${p("tenant")}, v_project.${p("id")}, coalesce(nullif(trim(v_input ->> 'name'), ''), 'Budget'), v_input ->> 'currency',
      (v_input ->> 'hoursBudget')::numeric, (v_input ->> 'amountBudget')::bigint,
      coalesce((v_input ->> 'warnBps')::integer, 8000), coalesce((v_input ->> 'stopBps')::integer, 10000),
      coalesce(nullif(v_input ->> 'mode', ''), 'warn'), auth.uid())
    on conflict (${b("project")}) do update set
      ${b("name")} = excluded.${b("name")}, ${b("currency")} = excluded.${b("currency")}, ${b("hoursBudget")} = excluded.${b("hoursBudget")},
      ${b("amountBudget")} = excluded.${b("amountBudget")}, ${b("warnBps")} = excluded.${b("warnBps")}, ${b("stopBps")} = excluded.${b("stopBps")},
      ${b("mode")} = excluded.${b("mode")}, ${b("updatedAt")} = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      ${invalid("PROJECT_BUDGET_INVALID", "hours, amounts and thresholds are zero or more, warn is not above stop, and mode is ignore, warn or stop")}
  end;${writeExtraColumns(budgets, extras, "save_project_budget.fields", `x.${b("id")} = v_row.${b("id")}`, "v_row")}
  if save_project_budget.lines is not null then
    delete from ${lines} x where x.${l("budget")} = v_row.${b("id")};
    for v_line in select value from jsonb_array_elements(save_project_budget.lines) loop
      begin
        if coalesce(v_line ->> 'kind', '') = 'task' and not exists (
          select 1 from ${tasks.table("items")} y
          where y.${w("id")} = (v_line ->> 'taskId')::uuid and y.${w("tenant")} = v_row.${b("tenant")}
        ) then
          ${invalid("PROJECT_BUDGET_LINE_INVALID", "the work item is unknown or not in this organization")}
        end if;
        insert into ${lines} (${l("tenant")}, ${l("budget")}, ${l("position")}, ${l("kind")}, ${l("label")}, ${l("task")}, ${l("user")}, ${l("hours")}, ${l("amount")})
        values (v_row.${b("tenant")}, v_row.${b("id")}, v_position, v_line ->> 'kind', coalesce(nullif(trim(v_line ->> 'label'), ''), ''),
          (v_line ->> 'taskId')::uuid, (v_line ->> 'userId')::uuid, (v_line ->> 'hours')::numeric, (v_line ->> 'amount')::bigint);
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
          ${invalid("PROJECT_BUDGET_LINE_INVALID", "a line is a task with a taskId or a role with a userId, has a label, and its hours and amount are zero or more")}
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  if v_existed then
    ${record("project_budget.updated", "v_row", "updated a project budget")}
  else
    ${record("project_budget.created", "v_row", "created a project budget")}
  end if;
  select * into v_row from ${budgets} x where x.${b("id")} = v_row.${b("id")};
  return ${budgetJson("v_row")};
end;
$$;
${userGrant(`${fn("save_project_budget")}(${idType}, uuid, jsonb, jsonb${extra.type})`)}

-- A project's budget with its lines.
create or replace function ${fn("get_project_budget")}(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${budgets}%rowtype;
begin
  select * into v_row from ${budgets} x where x.${b("project")} = get_project_budget.project_id;
  if not found or not ${can(`v_row.${b("tenant")}`, read)} then
    ${budgetMissing}
  end if;
  return ${budgetJson("v_row")};
end;
$$;
${userGrant(`${fn("get_project_budget")}(uuid)`)}

-- The budgets of an organization, newest first.
create or replace function ${fn("list_project_budgets")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("list_project_budgets.tenant", read)} then
    ${fail("PROJECT_BUDGET_FORBIDDEN", "not allowed to read project budgets")}
  end if;
  return (
    select coalesce(jsonb_agg(${budgetJson("x")} order by x.${b("createdAt")} desc), '[]'::jsonb)
    from ${budgets} x where x.${b("tenant")} = list_project_budgets.tenant
  );
end;
$$;
${userGrant(`${fn("list_project_budgets")}(${idType})`)}

-- Removes a project's budget and its lines. Returns the budget it removed.
create or replace function ${fn("delete_project_budget")}(project_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${budgets}%rowtype;
  v_result jsonb;
begin
  select * into v_row from ${budgets} x where x.${b("project")} = delete_project_budget.project_id;
  if not found or not ${can(`v_row.${b("tenant")}`, read)} then
    ${budgetMissing}
  end if;
  if not ${can(`v_row.${b("tenant")}`, manage)} then
    ${fail("PROJECT_BUDGET_FORBIDDEN", "not allowed to manage project budgets")}
  end if;
  v_result := ${budgetJson("v_row")};
  delete from ${budgets} x where x.${b("id")} = v_row.${b("id")};
  ${record("project_budget.deleted", "v_row", "deleted a project budget")}
  return v_result;
end;
$$;
${userGrant(`${fn("delete_project_budget")}(uuid)`)}

-- What a project has used against its budget, for the functions below, which
-- check access first. Hours count all finished time on the project and its
-- work items. Cost is the time at the rate card's cost in the budget's
-- currency; the time of another currency is counted in otherCurrencyHours.
-- extra_hours and extra_amount are work still to be logged.
create or replace function ${fn("project_budget_figures")}(project_id uuid, extra_hours numeric, extra_amount bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project ${tasks.table("projects")}%rowtype;
  v_budget ${budgets}%rowtype;
  v_has boolean;
  v_actual jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_hours numeric;
  v_cost bigint := 0;
  v_hours_bps integer;
  v_amount_bps integer;
  v_status text := 'ok';
  v_used integer;
begin
  select * into v_project from ${tasks.table("projects")} x where x.${p("id")} = project_budget_figures.project_id;
  select * into v_budget from ${budgets} x where x.${b("project")} = project_budget_figures.project_id;
  v_has := found;
  with ${spent},
  money as (
    select s.cost_currency as currency, round(s.seconds / 3600.0 * s.cost)::bigint as cost, 0::bigint as billed, 0::bigint as unbilled
    from spent s where s.cost is not null
    union all
    select s.billed_currency, 0, round(s.billed_seconds / 3600.0 * s.billed_rate)::bigint, 0
    from spent s where s.billed_rate is not null
    union all
    select s.rate_currency, 0, 0, round(s.seconds / 3600.0 * s.rate)::bigint
    from spent s where s.billable and not s.is_billed and s.rate is not null
  )
  select jsonb_build_object(
    'hours', (select round(coalesce(sum(s.seconds), 0) / 3600.0, 2) from spent s),
    'uncostedHours', (select round(coalesce(sum(s.seconds) filter (where s.cost is null), 0) / 3600.0, 2) from spent s),
    'unratedHours', (select round(coalesce(sum(s.seconds) filter (where s.billable and not s.is_billed and s.rate is null), 0) / 3600.0, 2) from spent s),
    'otherCurrencyHours', (select round(coalesce(sum(s.seconds) filter (where v_has and s.cost is not null and s.cost_currency <> v_budget.${b("currency")}), 0) / 3600.0, 2) from spent s),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billed', t.billed::text,
        'unbilled', t.unbilled::text, 'margin', (t.billed - t.cost)::text, 'forecastMargin', (t.billed + t.unbilled - t.cost)::text) order by t.currency), '[]'::jsonb)
      from (select m.currency, sum(m.cost)::bigint as cost, sum(m.billed)::bigint as billed, sum(m.unbilled)::bigint as unbilled
        from money m group by m.currency) t))
  into v_actual;
  v_hours := (v_actual ->> 'hours')::numeric;
  if v_has then
    v_cost := coalesce((select (t ->> 'cost')::bigint from jsonb_array_elements(v_actual -> 'totals') t where t ->> 'currency' = v_budget.${b("currency")}), 0);
    if coalesce(v_budget.${b("hoursBudget")}, 0) > 0 then
      v_hours_bps := round((v_hours + coalesce(project_budget_figures.extra_hours, 0)) * 10000 / v_budget.${b("hoursBudget")});
    end if;
    if coalesce(v_budget.${b("amountBudget")}, 0) > 0 then
      v_amount_bps := round((v_cost + coalesce(project_budget_figures.extra_amount, 0)) * 10000.0 / v_budget.${b("amountBudget")});
    end if;
    v_used := greatest(coalesce(v_hours_bps, 0), coalesce(v_amount_bps, 0));
    if v_used >= v_budget.${b("stopBps")} then
      v_status := 'stop';
    elsif v_used >= v_budget.${b("warnBps")} then
      v_status := 'warn';
    end if;
    with ${spent}
    select coalesce(jsonb_agg(jsonb_build_object('id', ln.${l("id")}, 'kind', ln.${l("kind")}, 'label', ln.${l("label")},
        'taskId', ln.${l("task")}, 'userId', ln.${l("user")}, 'hoursBudget', ln.${l("hours")}, 'amountBudget', ln.${l("amount")}::text,
        'hours', round(coalesce(a.seconds, 0) / 3600.0, 2), 'cost', coalesce(a.cost, 0)::text) order by ln.${l("position")}), '[]'::jsonb)
    into v_lines
    from ${lines} ln
    left join lateral (
      select sum(s.seconds) as seconds,
        sum(round(s.seconds / 3600.0 * s.cost)) filter (where s.cost is not null and s.cost_currency = v_budget.${b("currency")}) as cost
      from spent s
      where (ln.${l("kind")} = 'task' and s.subject_type = ${sqlString(taskType(tasks))} and s.subject_id = ln.${l("task")}::text)
        or (ln.${l("kind")} = 'role' and s.user_id = ln.${l("user")})
    ) a on true
    where ln.${l("budget")} = v_budget.${b("id")};
  end if;
  return jsonb_build_object(
    'projectId', v_project.${p("id")},
    'organizationId', v_project.${p("tenant")},
    'hours', v_actual -> 'hours',
    'uncostedHours', v_actual -> 'uncostedHours',
    'unratedHours', v_actual -> 'unratedHours',
    'otherCurrencyHours', v_actual -> 'otherCurrencyHours',
    'totals', v_actual -> 'totals',
    'budget', case when v_has then jsonb_build_object(
      'id', v_budget.${b("id")}, 'name', v_budget.${b("name")}, 'currency', v_budget.${b("currency")},
      'hoursBudget', v_budget.${b("hoursBudget")}, 'amountBudget', v_budget.${b("amountBudget")}::text,
      'warnBps', v_budget.${b("warnBps")}, 'stopBps', v_budget.${b("stopBps")}, 'mode', v_budget.${b("mode")}) end,
    'hoursUsedBps', v_hours_bps,
    'amountUsedBps', v_amount_bps,
    'costUsed', case when v_has then v_cost::text end,
    'status', case when v_has then v_status else 'none' end,
    'lines', v_lines);
end;
$$;
revoke execute on function ${fn("project_budget_figures")}(uuid, numeric, bigint) from public, anon, authenticated;

-- A project's profitability: hours and cost against the budget, per line,
-- with the margin per currency. Margin is the time billed on invoices less
-- its cost; forecastMargin adds the billable time not yet billed at its rate.
create or replace function ${fn("project_profitability")}(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project ${tasks.table("projects")}%rowtype;
begin${projectGuard("project_profitability.project_id", read)}
  return ${fn("project_budget_figures")}(v_project.${p("id")}, 0, 0);
end;
$$;
${userGrant(`${fn("project_profitability")}(uuid)`)}

-- Whether logging more time stays inside the budget. Returns the figures with
-- extra_hours and extra_amount added. A project in stop mode that the work
-- would take to its stop threshold raises a conflict instead.
create or replace function ${fn("check_project_budget")}(project_id uuid, extra_hours numeric default 0, extra_amount bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project ${tasks.table("projects")}%rowtype;
  v_result jsonb;
begin${projectGuard("check_project_budget.project_id", read)}
  v_result := ${fn("project_budget_figures")}(v_project.${p("id")}, check_project_budget.extra_hours, check_project_budget.extra_amount);
  if v_result #>> '{budget,mode}' = 'stop' and v_result ->> 'status' = 'stop' then
    ${conflict("PROJECT_BUDGET_STOPPED", "the project budget is used up")}
  end if;
  return v_result;
end;
$$;
${userGrant(`${fn("check_project_budget")}(uuid, numeric, bigint)`)}

-- The billable time no invoice has billed, by how long ago it was worked on
-- as_of (today by default), valued at its rate: 0 to 30, 31 to 60, 61 to 90
-- and more than 90 days.
create or replace function ${fn("project_unbilled_ageing")}(project_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project ${tasks.table("projects")}%rowtype;
  v_as_of date := coalesce(project_unbilled_ageing.as_of, current_date);
begin${projectGuard("project_unbilled_ageing.project_id", read)}
  return (
    with ${spent},
    open as (
      select s.seconds, s.rate, s.rate_currency,
        case when v_as_of - s.started_on <= 30 then '0-30' when v_as_of - s.started_on <= 60 then '31-60'
          when v_as_of - s.started_on <= 90 then '61-90' else '90+' end as bucket
      from spent s where s.billable and not s.is_billed and s.started_on <= v_as_of
    )
    select jsonb_build_object(
      'projectId', v_project.${p("id")}, 'asOf', v_as_of,
      'unratedHours', (select round(coalesce(sum(o.seconds) filter (where o.rate is null), 0) / 3600.0, 2) from open o),
      'buckets', (select jsonb_agg(jsonb_build_object(
          'bucket', k.bucket,
          'hours', (select round(coalesce(sum(o.seconds), 0) / 3600.0, 2) from open o where o.bucket = k.bucket),
          'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'amount', t.amount::text) order by t.currency), '[]'::jsonb)
            from (select o.rate_currency as currency, sum(round(o.seconds / 3600.0 * o.rate))::bigint as amount
              from open o where o.bucket = k.bucket and o.rate is not null group by o.rate_currency) t)
        ) order by k.ord)
        from (values ('0-30', 1), ('31-60', 2), ('61-90', 3), ('90+', 4)) k(bucket, ord)))
  );
end;
$$;
${userGrant(`${fn("project_unbilled_ageing")}(uuid, date)`)}

-- What billing the project now would charge: the unbilled billable time per
-- person and rate, with the totals per currency. The preview saves nothing.
create or replace function ${fn("project_billing_preview")}(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project ${tasks.table("projects")}%rowtype;
begin${projectGuard("project_billing_preview.project_id", read)}
  return (
    with ${spent},
    open as (
      select s.user_id, s.seconds, s.rate, s.rate_currency
      from spent s where s.billable and not s.is_billed
    ),
    grouped as (
      select o.user_id, o.rate, o.rate_currency as currency, sum(o.seconds) as seconds,
        case when o.rate is null then null else sum(round(o.seconds / 3600.0 * o.rate))::bigint end as amount
      from open o group by o.user_id, o.rate, o.rate_currency
    )
    select jsonb_build_object(
      'projectId', v_project.${p("id")},
      'hours', (select round(coalesce(sum(o.seconds), 0) / 3600.0, 2) from open o),
      'unratedHours', (select round(coalesce(sum(o.seconds) filter (where o.rate is null), 0) / 3600.0, 2) from open o),
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('userId', g.user_id, 'hours', round(g.seconds / 3600.0, 2),
          'rate', g.rate::text, 'currency', g.currency, 'amount', g.amount::text) order by g.user_id, g.rate), '[]'::jsonb) from grouped g),
      'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'amount', t.amount::text) order by t.currency), '[]'::jsonb)
        from (select g.currency, sum(g.amount)::bigint as amount from grouped g where g.amount is not null group by g.currency) t)
    )
  );
end;
$$;
${userGrant(`${fn("project_billing_preview")}(uuid)`)}
`;
}
