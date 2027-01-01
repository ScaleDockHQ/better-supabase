-- ==== alone: schema supabase/schemas/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block project-budgets@1 managed
-- @bsb-hash sha256:5fa9460c152b9bf5ed4c1737d8f4a84391655cd8cd4371f25a5b9dd090244601
-- Hours and money budgets per project with lines per work item or person, actuals from time entries at the rate card's cost and from invoiced time, warn and stop thresholds, a profitability view with margin, unbilled work ageing and a billing preview.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Project budgets: hours and money per project with lines per work item or
-- person, actuals from time entries at the rate card's cost and from invoiced
-- time, warn and stop thresholds, a margin view, unbilled work ageing and a
-- billing preview. Nothing here posts on the ledger.

-- A project's budget: hours and money to spend, the share of each that warns
-- and the share that stops further time, and what to do on reaching them.
-- Money is minor units of the budget's currency (ADR 0037).
create table "better_supabase"."project_budgets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "project_id" uuid not null unique references "better_supabase"."projects" ("id") on delete cascade,
  "name" text not null default 'Budget' constraint bsb_project_budgets_name_check check (length("name") >= 1 and length("name") <= 200),
  "currency" char(3) not null constraint bsb_project_budgets_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "hours_budget" numeric constraint bsb_project_budgets_hours_budget_check check ("hours_budget" is null or "hours_budget" >= 0),
  "amount_budget" bigint constraint bsb_project_budgets_amount_budget_check check ("amount_budget" is null or "amount_budget" >= 0),
  -- Shares of the budget in basis points: 8000 is 80%.
  "warn_bps" integer not null default 8000 constraint bsb_project_budgets_warn_bps_check check ("warn_bps" >= 1 and "warn_bps" <= 100000),
  "stop_bps" integer not null default 10000 constraint bsb_project_budgets_stop_bps_check check ("stop_bps" >= 1 and "stop_bps" <= 100000),
  "mode" text not null default 'warn' constraint bsb_project_budgets_mode_check check ("mode" in ('ignore', 'warn', 'stop')),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_budgets_check check ("warn_bps" <= "stop_bps")
);
create index "project_budgets_tenant_idx" on "better_supabase"."project_budgets" ("tenant_id", "created_at" desc);
alter table "better_supabase"."project_budgets" enable row level security;
revoke all on "better_supabase"."project_budgets" from public, anon, authenticated;
grant select on "better_supabase"."project_budgets" to authenticated;
grant all on "better_supabase"."project_budgets" to service_role;
create policy bsb_project_budgets_read on "better_supabase"."project_budgets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A line of a budget: hours and money for one work item, or for one person
-- (a role). Lines are a breakdown the totals do not have to add up to.
create table "better_supabase"."project_budget_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_budget_lines_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_project_budget_lines_kind_check check ("kind" in ('task', 'role')),
  "label" text not null constraint bsb_project_budget_lines_label_check check (length("label") >= 1 and length("label") <= 200),
  "task_id" uuid,
  "user_id" uuid,
  "hours" numeric constraint bsb_project_budget_lines_hours_check check ("hours" is null or "hours" >= 0),
  "amount" bigint constraint bsb_project_budget_lines_amount_check check ("amount" is null or "amount" >= 0),
  unique ("budget_id", "position"),
  constraint bsb_project_budget_lines_check check (("kind" = 'task' and "task_id" is not null and "user_id" is null)
    or ("kind" = 'role' and "user_id" is not null and "task_id" is null))
);
alter table "better_supabase"."project_budget_lines" enable row level security;
revoke all on "better_supabase"."project_budget_lines" from public, anon, authenticated;
grant select on "better_supabase"."project_budget_lines" to authenticated;
grant all on "better_supabase"."project_budget_lines" to service_role;
create policy bsb_project_budget_lines_read on "better_supabase"."project_budget_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- How a project is billed, next to its budget: one row per budget.
create table "better_supabase"."project_billing_methods" (
  "budget_id" uuid primary key references "better_supabase"."project_budgets" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "method" text not null constraint bsb_project_billing_methods_method_check check ("method" in ('fixed_price', 'time_and_materials', 'hours_card', 'subscription', 'per_phase')),
  -- The prepaid card that pays for time under the hours_card method.
  "hours_card_id" uuid references "better_supabase"."hours_cards" ("id") on delete set null,
  -- The fee per period under the subscription method, in minor units.
  "fee" bigint constraint bsb_project_billing_methods_fee_check check ("fee" is null or "fee" >= 0),
  "interval" text constraint bsb_project_billing_methods_interval_check check ("interval" in ('monthly', 'quarterly', 'yearly')),
  "starts_on" date,
  "ends_on" date,
  "last_billed_period" date,
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_billing_methods_check check ("method" <> 'subscription' or ("fee" is not null and "interval" is not null and "starts_on" is not null)),
  constraint bsb_project_billing_methods_check1 check ("method" <> 'hours_card' or "hours_card_id" is not null)
);
create index "project_billing_methods_tenant_idx" on "better_supabase"."project_billing_methods" ("tenant_id");
create index "project_billing_methods_card_idx" on "better_supabase"."project_billing_methods" ("hours_card_id");
alter table "better_supabase"."project_billing_methods" enable row level security;
revoke all on "better_supabase"."project_billing_methods" from public, anon, authenticated;
grant select on "better_supabase"."project_billing_methods" to authenticated;
grant all on "better_supabase"."project_billing_methods" to service_role;
create policy bsb_project_billing_methods_read on "better_supabase"."project_billing_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A phase of a project billed on its own, under the per_phase method.
create table "better_supabase"."project_phase_fees" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_phase_fees_position_check check ("position" >= 0),
  "label" text not null constraint bsb_project_phase_fees_label_check check (length("label") >= 1 and length("label") <= 200),
  "amount" bigint not null constraint bsb_project_phase_fees_amount_check check ("amount" >= 0),
  "completed_at" timestamptz,
  "billed_at" timestamptz,
  unique ("budget_id", "position"),
  constraint bsb_project_phase_fees_check check ("billed_at" is null or "completed_at" is not null)
);
alter table "better_supabase"."project_phase_fees" enable row level security;
revoke all on "better_supabase"."project_phase_fees" from public, anon, authenticated;
grant select on "better_supabase"."project_phase_fees" to authenticated;
grant all on "better_supabase"."project_phase_fees" to service_role;
create policy bsb_project_phase_fees_read on "better_supabase"."project_phase_fees"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Extra work and reduced work (meer- en minderwerk) on a budget. A change is
-- a positive amount of hours and money in one direction; only an approved one
-- moves the budget.
create table "better_supabase"."project_change_orders" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "number" integer not null constraint bsb_project_change_orders_number_check check ("number" > 0),
  "title" text not null constraint bsb_project_change_orders_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_project_change_orders_kind_check check ("kind" in ('addition', 'reduction')),
  "hours" numeric not null default 0 constraint bsb_project_change_orders_hours_check check ("hours" >= 0),
  "amount" bigint not null default 0 constraint bsb_project_change_orders_amount_check check ("amount" >= 0),
  "reason" text,
  "status" text not null default 'draft' constraint bsb_project_change_orders_status_check check ("status" in ('draft', 'submitted', 'approved', 'rejected', 'withdrawn')),
  "submitted_at" timestamptz,
  "decided_by" uuid,
  "decided_at" timestamptz,
  "decision_note" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("budget_id", "number"),
  constraint bsb_project_change_orders_check check ("hours" > 0 or "amount" > 0)
);
create index "project_change_orders_budget_idx" on "better_supabase"."project_change_orders" ("budget_id", "status");
create index "project_change_orders_tenant_idx" on "better_supabase"."project_change_orders" ("tenant_id");
alter table "better_supabase"."project_change_orders" enable row level security;
revoke all on "better_supabase"."project_change_orders" from public, anon, authenticated;
grant select on "better_supabase"."project_change_orders" to authenticated;
grant all on "better_supabase"."project_change_orders" to service_role;
create policy bsb_project_change_orders_read on "better_supabase"."project_change_orders"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Saves a project's budget, replacing the one it had. budget: { name,
-- currency, hoursBudget, amountBudget (minor units, text), warnBps, stopBps,
-- mode (ignore, warn or stop) }. lines: when given, replaces the budget's
-- lines: [{ kind (task or role), label, taskId or userId, hours, amount }].

create or replace function "better_supabase"."save_project_budget"(tenant uuid, project_id uuid, budget jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_project_budget.budget, '{}'::jsonb);
  v_project "better_supabase"."projects"%rowtype;
  v_row "better_supabase"."project_budgets"%rowtype;
  v_existed boolean;
  v_line jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_project_budget.tenant, 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select * into v_project from "better_supabase"."projects" x
    where x."id" = save_project_budget.project_id and x."tenant_id" = save_project_budget.tenant;
  if not found then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  if coalesce(v_input ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  if save_project_budget.lines is not null and jsonb_typeof(save_project_budget.lines) <> 'array' then
    raise exception 'lines must be a list' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  v_existed := exists (select 1 from "better_supabase"."project_budgets" x where x."project_id" = v_project."id");
  begin
    insert into "better_supabase"."project_budgets" ("tenant_id", "project_id", "name", "currency", "hours_budget", "amount_budget",
      "warn_bps", "stop_bps", "mode", "created_by")
    values (v_project."tenant_id", v_project."id", coalesce(nullif(trim(v_input ->> 'name'), ''), 'Budget'), v_input ->> 'currency',
      (v_input ->> 'hoursBudget')::numeric, (v_input ->> 'amountBudget')::bigint,
      coalesce((v_input ->> 'warnBps')::integer, 8000), coalesce((v_input ->> 'stopBps')::integer, 10000),
      coalesce(nullif(v_input ->> 'mode', ''), 'warn'), auth.uid())
    on conflict ("project_id") do update set
      "name" = excluded."name", "currency" = excluded."currency", "hours_budget" = excluded."hours_budget",
      "amount_budget" = excluded."amount_budget", "warn_bps" = excluded."warn_bps", "stop_bps" = excluded."stop_bps",
      "mode" = excluded."mode", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'hours, amounts and thresholds are zero or more, warn is not above stop, and mode is ignore, warn or stop' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end;
  if save_project_budget.lines is not null then
    delete from "better_supabase"."project_budget_lines" x where x."budget_id" = v_row."id";
    for v_line in select value from jsonb_array_elements(save_project_budget.lines) loop
      begin
        if coalesce(v_line ->> 'kind', '') = 'task' and not exists (
          select 1 from "better_supabase"."tasks" y
          where y."id" = (v_line ->> 'taskId')::uuid and y."tenant_id" = v_row."tenant_id"
        ) then
          raise exception 'the work item is unknown or not in this organization' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
        end if;
        insert into "better_supabase"."project_budget_lines" ("tenant_id", "budget_id", "position", "kind", "label", "task_id", "user_id", "hours", "amount")
        values (v_row."tenant_id", v_row."id", v_position, v_line ->> 'kind', coalesce(nullif(trim(v_line ->> 'label'), ''), ''),
          (v_line ->> 'taskId')::uuid, (v_line ->> 'userId')::uuid, (v_line ->> 'hours')::numeric, (v_line ->> 'amount')::bigint);
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
          raise exception 'a line is a task with a taskId or a role with a userId, has a label, and its hours and amount are zero or more' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  if v_existed then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's budget with its lines.
create or replace function "better_supabase"."get_project_budget"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = get_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_budget"(uuid) to authenticated, service_role;

-- The budgets of an organization, newest first.
create or replace function "better_supabase"."list_project_budgets"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_project_budgets.tenant, 'project_budgets.read'), false)) then
    raise exception 'not allowed to read project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'projectId', x."project_id",
      'name', x."name", 'currency', x."currency", 'hoursBudget', x."hours_budget",
      'amountBudget', x."amount_budget"::text, 'warnBps', x."warn_bps", 'stopBps', x."stop_bps",
      'mode', x."mode", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = x."id")) order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."project_budgets" x where x."tenant_id" = list_project_budgets.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_project_budgets"(uuid) from public, anon;
grant execute on function "better_supabase"."list_project_budgets"(uuid) to authenticated, service_role;

-- Removes a project's budget and its lines. Returns the budget it removed.
create or replace function "better_supabase"."delete_project_budget"(project_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = delete_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
  delete from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  null;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_project_budget"(uuid) to authenticated, service_role;

-- What a project has used against its budget, for the functions below, which
-- check access first. Hours count all finished time on the project and its
-- work items. Cost is the time at the rate card's cost in the budget's
-- currency; the time of another currency is counted in otherCurrencyHours.
-- extra_hours and extra_amount are work still to be logged.
create or replace function "better_supabase"."project_budget_figures"(project_id uuid, extra_hours numeric, extra_amount bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_budget "better_supabase"."project_budgets"%rowtype;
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
  select * into v_project from "better_supabase"."projects" x where x."id" = project_budget_figures.project_id;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = project_budget_figures.project_id;
  v_has := found;
  with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
    'otherCurrencyHours', (select round(coalesce(sum(s.seconds) filter (where v_has and s.cost is not null and s.cost_currency <> v_budget."currency"), 0) / 3600.0, 2) from spent s),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billed', t.billed::text,
        'unbilled', t.unbilled::text, 'margin', (t.billed - t.cost)::text, 'forecastMargin', (t.billed + t.unbilled - t.cost)::text) order by t.currency), '[]'::jsonb)
      from (select m.currency, sum(m.cost)::bigint as cost, sum(m.billed)::bigint as billed, sum(m.unbilled)::bigint as unbilled
        from money m group by m.currency) t))
  into v_actual;
  v_hours := (v_actual ->> 'hours')::numeric;
  if v_has then
    v_cost := coalesce((select (t ->> 'cost')::bigint from jsonb_array_elements(v_actual -> 'totals') t where t ->> 'currency' = v_budget."currency"), 0);
    if coalesce(v_budget."hours_budget", 0) > 0 then
      v_hours_bps := round((v_hours + coalesce(project_budget_figures.extra_hours, 0)) * 10000 / v_budget."hours_budget");
    end if;
    if coalesce(v_budget."amount_budget", 0) > 0 then
      v_amount_bps := round((v_cost + coalesce(project_budget_figures.extra_amount, 0)) * 10000.0 / v_budget."amount_budget");
    end if;
    v_used := greatest(coalesce(v_hours_bps, 0), coalesce(v_amount_bps, 0));
    if v_used >= v_budget."stop_bps" then
      v_status := 'stop';
    elsif v_used >= v_budget."warn_bps" then
      v_status := 'warn';
    end if;
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  )
    select coalesce(jsonb_agg(jsonb_build_object('id', ln."id", 'kind', ln."kind", 'label', ln."label",
        'taskId', ln."task_id", 'userId', ln."user_id", 'hoursBudget', ln."hours", 'amountBudget', ln."amount"::text,
        'hours', round(coalesce(a.seconds, 0) / 3600.0, 2), 'cost', coalesce(a.cost, 0)::text) order by ln."position"), '[]'::jsonb)
    into v_lines
    from "better_supabase"."project_budget_lines" ln
    left join lateral (
      select sum(s.seconds) as seconds,
        sum(round(s.seconds / 3600.0 * s.cost)) filter (where s.cost is not null and s.cost_currency = v_budget."currency") as cost
      from spent s
      where (ln."kind" = 'task' and s.subject_type = 'task' and s.subject_id = ln."task_id"::text)
        or (ln."kind" = 'role' and s.user_id = ln."user_id")
    ) a on true
    where ln."budget_id" = v_budget."id";
  end if;
  return jsonb_build_object(
    'projectId', v_project."id",
    'organizationId', v_project."tenant_id",
    'hours', v_actual -> 'hours',
    'uncostedHours', v_actual -> 'uncostedHours',
    'unratedHours', v_actual -> 'unratedHours',
    'otherCurrencyHours', v_actual -> 'otherCurrencyHours',
    'totals', v_actual -> 'totals',
    'budget', case when v_has then jsonb_build_object(
      'id', v_budget."id", 'name', v_budget."name", 'currency', v_budget."currency",
      'hoursBudget', v_budget."hours_budget", 'amountBudget', v_budget."amount_budget"::text,
      'warnBps', v_budget."warn_bps", 'stopBps', v_budget."stop_bps", 'mode', v_budget."mode") end,
    'hoursUsedBps', v_hours_bps,
    'amountUsedBps', v_amount_bps,
    'costUsed', case when v_has then v_cost::text end,
    'status', case when v_has then v_status else 'none' end,
    'lines', v_lines);
end;
$$;
revoke execute on function "better_supabase"."project_budget_figures"(uuid, numeric, bigint) from public, anon, authenticated;

-- A project's profitability: hours and cost against the budget, per line,
-- with the margin per currency. Margin is the time billed on invoices less
-- its cost; forecastMargin adds the billable time not yet billed at its rate.
create or replace function "better_supabase"."project_profitability"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_profitability.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return "better_supabase"."project_budget_figures"(v_project."id", 0, 0);
end;
$$;
revoke execute on function "better_supabase"."project_profitability"(uuid) from public, anon;
grant execute on function "better_supabase"."project_profitability"(uuid) to authenticated, service_role;

-- Whether logging more time stays inside the budget. Returns the figures with
-- extra_hours and extra_amount added. A project in stop mode that the work
-- would take to its stop threshold raises a conflict instead.
create or replace function "better_supabase"."check_project_budget"(project_id uuid, extra_hours numeric default 0, extra_amount bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_result jsonb;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = check_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  v_result := "better_supabase"."project_budget_figures"(v_project."id", check_project_budget.extra_hours, check_project_budget.extra_amount);
  if v_result #>> '{budget,mode}' = 'stop' and v_result ->> 'status' = 'stop' then
    raise exception 'the project budget is used up' using errcode = 'PT409', hint = 'PROJECT_BUDGET_STOPPED';
  end if;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) to authenticated, service_role;

-- The billable time no invoice has billed, by how long ago it was worked on
-- as_of (today by default), valued at its rate: 0 to 30, 31 to 60, 61 to 90
-- and more than 90 days.
create or replace function "better_supabase"."project_unbilled_ageing"(project_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_as_of date := coalesce(project_unbilled_ageing.as_of, current_date);
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_unbilled_ageing.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
    open as (
      select s.seconds, s.rate, s.rate_currency,
        case when v_as_of - s.started_on <= 30 then '0-30' when v_as_of - s.started_on <= 60 then '31-60'
          when v_as_of - s.started_on <= 90 then '61-90' else '90+' end as bucket
      from spent s where s.billable and not s.is_billed and s.started_on <= v_as_of
    )
    select jsonb_build_object(
      'projectId', v_project."id", 'asOf', v_as_of,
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
revoke execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) from public, anon;
grant execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) to authenticated, service_role;

-- What billing the project now would charge: the unbilled billable time per
-- person and rate, with the totals per currency. The preview saves nothing.
create or replace function "better_supabase"."project_billing_preview"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_billing_preview.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
      'projectId', v_project."id",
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
revoke execute on function "better_supabase"."project_billing_preview"(uuid) from public, anon;
grant execute on function "better_supabase"."project_billing_preview"(uuid) to authenticated, service_role;

-- Sets how a project is billed: attrs is { method (fixed_price,
-- time_and_materials, hours_card, subscription or per_phase), hoursCardId, fee
-- (minor units), interval (monthly, quarterly or yearly), startsOn, endsOn }.
-- phases, for per_phase, replaces the phase fees: [{ label, amount }]. Needs
-- project_budgets.manage.
create or replace function "better_supabase"."save_project_billing_method"(tenant uuid, project_id uuid, attrs jsonb, phases jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(save_project_billing_method.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
  v_phase jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = save_project_billing_method.project_id and x."tenant_id" = save_project_billing_method.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  if save_project_billing_method.phases is not null and jsonb_typeof(save_project_billing_method.phases) <> 'array' then
    raise exception 'phases must be a list' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end if;
  begin
    insert into "better_supabase"."project_billing_methods" ("budget_id", "tenant_id", "method", "hours_card_id", "fee", "interval", "starts_on", "ends_on")
    values (v_budget."id", v_budget."tenant_id", v_a ->> 'method', (v_a ->> 'hoursCardId')::uuid, (v_a ->> 'fee')::bigint, v_a ->> 'interval', (v_a ->> 'startsOn')::date, (v_a ->> 'endsOn')::date)
    on conflict ("budget_id") do update set "method" = excluded."method", "hours_card_id" = excluded."hours_card_id", "fee" = excluded."fee",
      "interval" = excluded."interval", "starts_on" = excluded."starts_on", "ends_on" = excluded."ends_on", "updated_at" = now()
    returning * into v_row;
    if save_project_billing_method.phases is not null then
      if exists (select 1 from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id" and y."billed_at" is not null) then
        raise exception 'a billed phase cannot be replaced' using errcode = 'PT409', hint = 'PROJECT_PHASE_BILLED';
      end if;
      delete from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id";
      for v_phase in select value from jsonb_array_elements(save_project_billing_method.phases) loop
        insert into "better_supabase"."project_phase_fees" ("tenant_id", "budget_id", "position", "label", "amount")
        values (v_budget."tenant_id", v_budget."id", v_position, coalesce(v_phase ->> 'label', ''), (v_phase ->> 'amount')::bigint);
        v_position := v_position + 1;
      end loop;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or foreign_key_violation then
    raise exception 'the method is incomplete: subscription needs a fee, interval and start, hours_card needs a known card, and phases need a label and an amount' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's billing method with its phase fees, or null when none is set.
create or replace function "better_supabase"."get_project_billing_method"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = get_project_billing_method.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."project_billing_methods" x where x."budget_id" = v_budget."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_billing_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_billing_method"(uuid) to authenticated, service_role;

-- Marks a phase complete or billed: attrs is { complete, billed } as booleans.
-- Needs project_budgets.manage.
create or replace function "better_supabase"."update_project_phase"(phase_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a jsonb := coalesce(update_project_phase.attrs, '{}'::jsonb);
  v_row "better_supabase"."project_phase_fees"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_phase_fees" x where x."id" = update_project_phase.phase_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such phase you can read' using errcode = 'P0002', hint = 'PROJECT_PHASE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  begin
    update "better_supabase"."project_phase_fees" x set
      "completed_at" = case when v_a ? 'complete' then (case when (v_a ->> 'complete')::boolean then coalesce(x."completed_at", now()) end) else x."completed_at" end,
      "billed_at" = case when v_a ? 'billed' then (case when (v_a ->> 'billed')::boolean then coalesce(x."billed_at", now()) end) else x."billed_at" end
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or invalid_text_representation then
    raise exception 'a phase must be complete before it is billed' using errcode = '22023', hint = 'PROJECT_PHASE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'budgetId', v_row."budget_id", 'label', v_row."label", 'amount', v_row."amount"::text, 'completedAt', v_row."completed_at", 'billedAt', v_row."billed_at");
end;
$$;
revoke execute on function "better_supabase"."update_project_phase"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_project_phase"(uuid, jsonb) to authenticated, service_role;

-- Starts a change order on a project's budget: attrs is { title, kind
-- (addition or reduction), hours, amount (minor units), reason }. It is a draft
-- until submitted. Needs project_budgets.manage.
create or replace function "better_supabase"."create_change_order"(tenant uuid, project_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_change_order.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_change_orders"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = create_change_order.project_id and x."tenant_id" = create_change_order.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('change_order:' || v_budget."id"::text, 0));
  begin
    insert into "better_supabase"."project_change_orders" ("tenant_id", "budget_id", "number", "title", "kind", "hours", "amount", "reason", "created_by")
    values (v_budget."tenant_id", v_budget."id",
      coalesce((select max(y."number") from "better_supabase"."project_change_orders" y where y."budget_id" = v_budget."id"), 0) + 1,
      coalesce(v_a ->> 'title', ''), v_a ->> 'kind', coalesce((v_a ->> 'hours')::numeric, 0), coalesce((v_a ->> 'amount')::bigint, 0), v_a ->> 'reason', auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a change order has a title, a kind of addition or reduction and hours or an amount above zero' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) to authenticated, service_role;

-- Moves a change order along: action is submit (draft to submitted), withdraw
-- (a draft or submitted one), approve or reject (a submitted one). An approved
-- change moves the budget; a decided one is final. Needs project_budgets.manage.
create or replace function "better_supabase"."decide_change_order"(change_id uuid, action text, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."project_change_orders"%rowtype;
  v_to text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_change_orders" x where x."id" = decide_change_order.change_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such change order you can read' using errcode = 'P0002', hint = 'BUDGET_CHANGE_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select k.t into v_to from (values
    ('submit', 'draft', 'submitted'), ('approve', 'submitted', 'approved'), ('reject', 'submitted', 'rejected'),
    ('withdraw', 'draft', 'withdrawn'), ('withdraw', 'submitted', 'withdrawn')) as k(a, f, t)
  where k.a = decide_change_order.action and k.f = v_row."status";
  if v_to is null then
    if decide_change_order.action not in ('submit', 'approve', 'reject', 'withdraw') then
      raise exception 'action is submit, approve, reject or withdraw' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
    end if;
    raise exception 'the change order is not in a state that action applies to' using errcode = 'PT409', hint = 'BUDGET_CHANGE_ORDER_STATE';
  end if;
  update "better_supabase"."project_change_orders" x set "status" = v_to,
    "submitted_at" = case when v_to = 'submitted' then now() else x."submitted_at" end,
    "decided_by" = case when v_to in ('approved', 'rejected') then auth.uid() else x."decided_by" end,
    "decided_at" = case when v_to in ('approved', 'rejected') then now() else x."decided_at" end,
    "decision_note" = case when v_to in ('approved', 'rejected') then decide_change_order.note else x."decision_note" end
  where x."id" = v_row."id" returning * into v_row;
  if v_to = 'submitted' then
    null;
  elsif v_to = 'approved' then
    null;
  elsif v_to = 'rejected' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."decide_change_order"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."decide_change_order"(uuid, text, text) to authenticated, service_role;

-- The change orders of a project's budget, oldest first. status narrows them.
create or replace function "better_supabase"."list_change_orders"(project_id uuid, status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = list_change_orders.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'budgetId', q."budget_id", 'number', q."number", 'title', q."title", 'kind', q."kind", 'hours', q."hours"::text, 'amount', q."amount"::text, 'reason', q."reason", 'status', q."status", 'submittedAt', q."submitted_at", 'decidedBy', q."decided_by", 'decidedAt', q."decided_at", 'decisionNote', q."decision_note", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."number"), '[]'::jsonb)
    from "better_supabase"."project_change_orders" q
    where q."budget_id" = v_budget."id" and (list_change_orders.status is null or q."status" = list_change_orders.status)
  );
end;
$$;
revoke execute on function "better_supabase"."list_change_orders"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_change_orders"(uuid, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."project_budgets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budgets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budgets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budgets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_billing_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_billing_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_billing_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_billing_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_phase_fees" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_phase_fees" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_phase_fees" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_phase_fees" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_change_orders" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_change_orders" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_change_orders" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_change_orders" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_budget_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budget_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budget_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budget_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "project_phase_fees_tenant_idx" on "better_supabase"."project_phase_fees" ("tenant_id");
create index "project_budget_lines_tenant_idx" on "better_supabase"."project_budget_lines" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."project_budgets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."project_billing_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What project-budgets declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_project_budgets"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"project-budgets","level":6,"operations":{"read":"project_budgets.read","manage":"project_budgets.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_project_budgets"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_project_budgets"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block-data project-budgets
-- @bsb-hash sha256:9c5009c40951f3cf59a207824900c5b6570a4b022f838101bbd57a94859a555f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('project-budgets', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block project-budgets@1 managed
-- @bsb-hash sha256:9ce17edc3a5fca3e23e842aa1164c8946d76ed87634feb407573bc252e026e1a
-- Hours and money budgets per project with lines per work item or person, actuals from time entries at the rate card's cost and from invoiced time, warn and stop thresholds, a profitability view with margin, unbilled work ageing and a billing preview.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Project budgets: hours and money per project with lines per work item or
-- person, actuals from time entries at the rate card's cost and from invoiced
-- time, warn and stop thresholds, a margin view, unbilled work ageing and a
-- billing preview. Nothing here posts on the ledger.

-- A project's budget: hours and money to spend, the share of each that warns
-- and the share that stops further time, and what to do on reaching them.
-- Money is minor units of the budget's currency (ADR 0037).
create table "better_supabase"."project_budgets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "project_id" uuid not null unique references "better_supabase"."projects" ("id") on delete cascade,
  "name" text not null default 'Budget' constraint bsb_project_budgets_name_check check (length("name") >= 1 and length("name") <= 200),
  "currency" char(3) not null constraint bsb_project_budgets_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "hours_budget" numeric constraint bsb_project_budgets_hours_budget_check check ("hours_budget" is null or "hours_budget" >= 0),
  "amount_budget" bigint constraint bsb_project_budgets_amount_budget_check check ("amount_budget" is null or "amount_budget" >= 0),
  -- Shares of the budget in basis points: 8000 is 80%.
  "warn_bps" integer not null default 8000 constraint bsb_project_budgets_warn_bps_check check ("warn_bps" >= 1 and "warn_bps" <= 100000),
  "stop_bps" integer not null default 10000 constraint bsb_project_budgets_stop_bps_check check ("stop_bps" >= 1 and "stop_bps" <= 100000),
  "mode" text not null default 'warn' constraint bsb_project_budgets_mode_check check ("mode" in ('ignore', 'warn', 'stop')),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_budgets_check check ("warn_bps" <= "stop_bps")
);
create index "project_budgets_tenant_idx" on "better_supabase"."project_budgets" ("tenant_id", "created_at" desc);
alter table "better_supabase"."project_budgets" enable row level security;
revoke all on "better_supabase"."project_budgets" from public, anon, authenticated;
grant select on "better_supabase"."project_budgets" to authenticated;
grant all on "better_supabase"."project_budgets" to service_role;
create policy bsb_project_budgets_read on "better_supabase"."project_budgets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A line of a budget: hours and money for one work item, or for one person
-- (a role). Lines are a breakdown the totals do not have to add up to.
create table "better_supabase"."project_budget_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_budget_lines_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_project_budget_lines_kind_check check ("kind" in ('task', 'role')),
  "label" text not null constraint bsb_project_budget_lines_label_check check (length("label") >= 1 and length("label") <= 200),
  "task_id" uuid,
  "user_id" uuid,
  "hours" numeric constraint bsb_project_budget_lines_hours_check check ("hours" is null or "hours" >= 0),
  "amount" bigint constraint bsb_project_budget_lines_amount_check check ("amount" is null or "amount" >= 0),
  unique ("budget_id", "position"),
  constraint bsb_project_budget_lines_check check (("kind" = 'task' and "task_id" is not null and "user_id" is null)
    or ("kind" = 'role' and "user_id" is not null and "task_id" is null))
);
alter table "better_supabase"."project_budget_lines" enable row level security;
revoke all on "better_supabase"."project_budget_lines" from public, anon, authenticated;
grant select on "better_supabase"."project_budget_lines" to authenticated;
grant all on "better_supabase"."project_budget_lines" to service_role;
create policy bsb_project_budget_lines_read on "better_supabase"."project_budget_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- How a project is billed, next to its budget: one row per budget.
create table "better_supabase"."project_billing_methods" (
  "budget_id" uuid primary key references "better_supabase"."project_budgets" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "method" text not null constraint bsb_project_billing_methods_method_check check ("method" in ('fixed_price', 'time_and_materials', 'hours_card', 'subscription', 'per_phase')),
  -- The prepaid card that pays for time under the hours_card method.
  "hours_card_id" uuid references "better_supabase"."hours_cards" ("id") on delete set null,
  -- The fee per period under the subscription method, in minor units.
  "fee" bigint constraint bsb_project_billing_methods_fee_check check ("fee" is null or "fee" >= 0),
  "interval" text constraint bsb_project_billing_methods_interval_check check ("interval" in ('monthly', 'quarterly', 'yearly')),
  "starts_on" date,
  "ends_on" date,
  "last_billed_period" date,
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_billing_methods_check check ("method" <> 'subscription' or ("fee" is not null and "interval" is not null and "starts_on" is not null)),
  constraint bsb_project_billing_methods_check1 check ("method" <> 'hours_card' or "hours_card_id" is not null)
);
create index "project_billing_methods_tenant_idx" on "better_supabase"."project_billing_methods" ("tenant_id");
create index "project_billing_methods_card_idx" on "better_supabase"."project_billing_methods" ("hours_card_id");
alter table "better_supabase"."project_billing_methods" enable row level security;
revoke all on "better_supabase"."project_billing_methods" from public, anon, authenticated;
grant select on "better_supabase"."project_billing_methods" to authenticated;
grant all on "better_supabase"."project_billing_methods" to service_role;
create policy bsb_project_billing_methods_read on "better_supabase"."project_billing_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A phase of a project billed on its own, under the per_phase method.
create table "better_supabase"."project_phase_fees" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_phase_fees_position_check check ("position" >= 0),
  "label" text not null constraint bsb_project_phase_fees_label_check check (length("label") >= 1 and length("label") <= 200),
  "amount" bigint not null constraint bsb_project_phase_fees_amount_check check ("amount" >= 0),
  "completed_at" timestamptz,
  "billed_at" timestamptz,
  unique ("budget_id", "position"),
  constraint bsb_project_phase_fees_check check ("billed_at" is null or "completed_at" is not null)
);
alter table "better_supabase"."project_phase_fees" enable row level security;
revoke all on "better_supabase"."project_phase_fees" from public, anon, authenticated;
grant select on "better_supabase"."project_phase_fees" to authenticated;
grant all on "better_supabase"."project_phase_fees" to service_role;
create policy bsb_project_phase_fees_read on "better_supabase"."project_phase_fees"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Extra work and reduced work (meer- en minderwerk) on a budget. A change is
-- a positive amount of hours and money in one direction; only an approved one
-- moves the budget.
create table "better_supabase"."project_change_orders" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "number" integer not null constraint bsb_project_change_orders_number_check check ("number" > 0),
  "title" text not null constraint bsb_project_change_orders_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_project_change_orders_kind_check check ("kind" in ('addition', 'reduction')),
  "hours" numeric not null default 0 constraint bsb_project_change_orders_hours_check check ("hours" >= 0),
  "amount" bigint not null default 0 constraint bsb_project_change_orders_amount_check check ("amount" >= 0),
  "reason" text,
  "status" text not null default 'draft' constraint bsb_project_change_orders_status_check check ("status" in ('draft', 'submitted', 'approved', 'rejected', 'withdrawn')),
  "submitted_at" timestamptz,
  "decided_by" uuid,
  "decided_at" timestamptz,
  "decision_note" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("budget_id", "number"),
  constraint bsb_project_change_orders_check check ("hours" > 0 or "amount" > 0)
);
create index "project_change_orders_budget_idx" on "better_supabase"."project_change_orders" ("budget_id", "status");
create index "project_change_orders_tenant_idx" on "better_supabase"."project_change_orders" ("tenant_id");
alter table "better_supabase"."project_change_orders" enable row level security;
revoke all on "better_supabase"."project_change_orders" from public, anon, authenticated;
grant select on "better_supabase"."project_change_orders" to authenticated;
grant all on "better_supabase"."project_change_orders" to service_role;
create policy bsb_project_change_orders_read on "better_supabase"."project_change_orders"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Saves a project's budget, replacing the one it had. budget: { name,
-- currency, hoursBudget, amountBudget (minor units, text), warnBps, stopBps,
-- mode (ignore, warn or stop) }. lines: when given, replaces the budget's
-- lines: [{ kind (task or role), label, taskId or userId, hours, amount }].

create or replace function "better_supabase"."save_project_budget"(tenant uuid, project_id uuid, budget jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_project_budget.budget, '{}'::jsonb);
  v_project "better_supabase"."projects"%rowtype;
  v_row "better_supabase"."project_budgets"%rowtype;
  v_existed boolean;
  v_line jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_project_budget.tenant, 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select * into v_project from "better_supabase"."projects" x
    where x."id" = save_project_budget.project_id and x."tenant_id" = save_project_budget.tenant;
  if not found then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  if coalesce(v_input ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  if save_project_budget.lines is not null and jsonb_typeof(save_project_budget.lines) <> 'array' then
    raise exception 'lines must be a list' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  v_existed := exists (select 1 from "better_supabase"."project_budgets" x where x."project_id" = v_project."id");
  begin
    insert into "better_supabase"."project_budgets" ("tenant_id", "project_id", "name", "currency", "hours_budget", "amount_budget",
      "warn_bps", "stop_bps", "mode", "created_by")
    values (v_project."tenant_id", v_project."id", coalesce(nullif(trim(v_input ->> 'name'), ''), 'Budget'), v_input ->> 'currency',
      (v_input ->> 'hoursBudget')::numeric, (v_input ->> 'amountBudget')::bigint,
      coalesce((v_input ->> 'warnBps')::integer, 8000), coalesce((v_input ->> 'stopBps')::integer, 10000),
      coalesce(nullif(v_input ->> 'mode', ''), 'warn'), auth.uid())
    on conflict ("project_id") do update set
      "name" = excluded."name", "currency" = excluded."currency", "hours_budget" = excluded."hours_budget",
      "amount_budget" = excluded."amount_budget", "warn_bps" = excluded."warn_bps", "stop_bps" = excluded."stop_bps",
      "mode" = excluded."mode", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'hours, amounts and thresholds are zero or more, warn is not above stop, and mode is ignore, warn or stop' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end;
  if save_project_budget.lines is not null then
    delete from "better_supabase"."project_budget_lines" x where x."budget_id" = v_row."id";
    for v_line in select value from jsonb_array_elements(save_project_budget.lines) loop
      begin
        if coalesce(v_line ->> 'kind', '') = 'task' and not exists (
          select 1 from "better_supabase"."tasks" y
          where y."id" = (v_line ->> 'taskId')::uuid and y."tenant_id" = v_row."tenant_id"
        ) then
          raise exception 'the work item is unknown or not in this organization' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
        end if;
        insert into "better_supabase"."project_budget_lines" ("tenant_id", "budget_id", "position", "kind", "label", "task_id", "user_id", "hours", "amount")
        values (v_row."tenant_id", v_row."id", v_position, v_line ->> 'kind', coalesce(nullif(trim(v_line ->> 'label'), ''), ''),
          (v_line ->> 'taskId')::uuid, (v_line ->> 'userId')::uuid, (v_line ->> 'hours')::numeric, (v_line ->> 'amount')::bigint);
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
          raise exception 'a line is a task with a taskId or a role with a userId, has a label, and its hours and amount are zero or more' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  if v_existed then
    perform "better_supabase".emit_event('project_budget.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'projectId', v_row."project_id", 'currency', v_row."currency", 'mode', v_row."mode"), 'project-budgets/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/project-budgets');
  perform better_supabase.audit_event(
    event_type => 'project_budget.updated',
    category => 'billing',
    target_type => 'project_budget',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'updated a project budget',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'projectId', v_row."project_id", 'currency', v_row."currency", 'mode', v_row."mode")
  );
  else
    perform "better_supabase".emit_event('project_budget.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'projectId', v_row."project_id", 'currency', v_row."currency", 'mode', v_row."mode"), 'project-budgets/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/project-budgets');
  perform better_supabase.audit_event(
    event_type => 'project_budget.created',
    category => 'billing',
    target_type => 'project_budget',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'created a project budget',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'projectId', v_row."project_id", 'currency', v_row."currency", 'mode', v_row."mode")
  );
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's budget with its lines.
create or replace function "better_supabase"."get_project_budget"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = get_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_budget"(uuid) to authenticated, service_role;

-- The budgets of an organization, newest first.
create or replace function "better_supabase"."list_project_budgets"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_project_budgets.tenant, 'project_budgets.read'), false)) then
    raise exception 'not allowed to read project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'projectId', x."project_id",
      'name', x."name", 'currency', x."currency", 'hoursBudget', x."hours_budget",
      'amountBudget', x."amount_budget"::text, 'warnBps', x."warn_bps", 'stopBps', x."stop_bps",
      'mode', x."mode", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = x."id")) order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."project_budgets" x where x."tenant_id" = list_project_budgets.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_project_budgets"(uuid) from public, anon;
grant execute on function "better_supabase"."list_project_budgets"(uuid) to authenticated, service_role;

-- Removes a project's budget and its lines. Returns the budget it removed.
create or replace function "better_supabase"."delete_project_budget"(project_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = delete_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
  delete from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  perform "better_supabase".emit_event('project_budget.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'projectId', v_row."project_id", 'currency', v_row."currency", 'mode', v_row."mode"), 'project-budgets/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/project-budgets');
  perform better_supabase.audit_event(
    event_type => 'project_budget.deleted',
    category => 'billing',
    target_type => 'project_budget',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'deleted a project budget',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'projectId', v_row."project_id", 'currency', v_row."currency", 'mode', v_row."mode")
  );
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_project_budget"(uuid) to authenticated, service_role;

-- What a project has used against its budget, for the functions below, which
-- check access first. Hours count all finished time on the project and its
-- work items. Cost is the time at the rate card's cost in the budget's
-- currency; the time of another currency is counted in otherCurrencyHours.
-- extra_hours and extra_amount are work still to be logged.
create or replace function "better_supabase"."project_budget_figures"(project_id uuid, extra_hours numeric, extra_amount bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_budget "better_supabase"."project_budgets"%rowtype;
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
  select * into v_project from "better_supabase"."projects" x where x."id" = project_budget_figures.project_id;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = project_budget_figures.project_id;
  v_has := found;
  with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
    'otherCurrencyHours', (select round(coalesce(sum(s.seconds) filter (where v_has and s.cost is not null and s.cost_currency <> v_budget."currency"), 0) / 3600.0, 2) from spent s),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billed', t.billed::text,
        'unbilled', t.unbilled::text, 'margin', (t.billed - t.cost)::text, 'forecastMargin', (t.billed + t.unbilled - t.cost)::text) order by t.currency), '[]'::jsonb)
      from (select m.currency, sum(m.cost)::bigint as cost, sum(m.billed)::bigint as billed, sum(m.unbilled)::bigint as unbilled
        from money m group by m.currency) t))
  into v_actual;
  v_hours := (v_actual ->> 'hours')::numeric;
  if v_has then
    v_cost := coalesce((select (t ->> 'cost')::bigint from jsonb_array_elements(v_actual -> 'totals') t where t ->> 'currency' = v_budget."currency"), 0);
    if coalesce(v_budget."hours_budget", 0) > 0 then
      v_hours_bps := round((v_hours + coalesce(project_budget_figures.extra_hours, 0)) * 10000 / v_budget."hours_budget");
    end if;
    if coalesce(v_budget."amount_budget", 0) > 0 then
      v_amount_bps := round((v_cost + coalesce(project_budget_figures.extra_amount, 0)) * 10000.0 / v_budget."amount_budget");
    end if;
    v_used := greatest(coalesce(v_hours_bps, 0), coalesce(v_amount_bps, 0));
    if v_used >= v_budget."stop_bps" then
      v_status := 'stop';
    elsif v_used >= v_budget."warn_bps" then
      v_status := 'warn';
    end if;
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  )
    select coalesce(jsonb_agg(jsonb_build_object('id', ln."id", 'kind', ln."kind", 'label', ln."label",
        'taskId', ln."task_id", 'userId', ln."user_id", 'hoursBudget', ln."hours", 'amountBudget', ln."amount"::text,
        'hours', round(coalesce(a.seconds, 0) / 3600.0, 2), 'cost', coalesce(a.cost, 0)::text) order by ln."position"), '[]'::jsonb)
    into v_lines
    from "better_supabase"."project_budget_lines" ln
    left join lateral (
      select sum(s.seconds) as seconds,
        sum(round(s.seconds / 3600.0 * s.cost)) filter (where s.cost is not null and s.cost_currency = v_budget."currency") as cost
      from spent s
      where (ln."kind" = 'task' and s.subject_type = 'task' and s.subject_id = ln."task_id"::text)
        or (ln."kind" = 'role' and s.user_id = ln."user_id")
    ) a on true
    where ln."budget_id" = v_budget."id";
  end if;
  return jsonb_build_object(
    'projectId', v_project."id",
    'organizationId', v_project."tenant_id",
    'hours', v_actual -> 'hours',
    'uncostedHours', v_actual -> 'uncostedHours',
    'unratedHours', v_actual -> 'unratedHours',
    'otherCurrencyHours', v_actual -> 'otherCurrencyHours',
    'totals', v_actual -> 'totals',
    'budget', case when v_has then jsonb_build_object(
      'id', v_budget."id", 'name', v_budget."name", 'currency', v_budget."currency",
      'hoursBudget', v_budget."hours_budget", 'amountBudget', v_budget."amount_budget"::text,
      'warnBps', v_budget."warn_bps", 'stopBps', v_budget."stop_bps", 'mode', v_budget."mode") end,
    'hoursUsedBps', v_hours_bps,
    'amountUsedBps', v_amount_bps,
    'costUsed', case when v_has then v_cost::text end,
    'status', case when v_has then v_status else 'none' end,
    'lines', v_lines);
end;
$$;
revoke execute on function "better_supabase"."project_budget_figures"(uuid, numeric, bigint) from public, anon, authenticated;

-- A project's profitability: hours and cost against the budget, per line,
-- with the margin per currency. Margin is the time billed on invoices less
-- its cost; forecastMargin adds the billable time not yet billed at its rate.
create or replace function "better_supabase"."project_profitability"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_profitability.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return "better_supabase"."project_budget_figures"(v_project."id", 0, 0);
end;
$$;
revoke execute on function "better_supabase"."project_profitability"(uuid) from public, anon;
grant execute on function "better_supabase"."project_profitability"(uuid) to authenticated, service_role;

-- Whether logging more time stays inside the budget. Returns the figures with
-- extra_hours and extra_amount added. A project in stop mode that the work
-- would take to its stop threshold raises a conflict instead.
create or replace function "better_supabase"."check_project_budget"(project_id uuid, extra_hours numeric default 0, extra_amount bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_result jsonb;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = check_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  v_result := "better_supabase"."project_budget_figures"(v_project."id", check_project_budget.extra_hours, check_project_budget.extra_amount);
  if v_result #>> '{budget,mode}' = 'stop' and v_result ->> 'status' = 'stop' then
    raise exception 'the project budget is used up' using errcode = 'PT409', hint = 'PROJECT_BUDGET_STOPPED';
  end if;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) to authenticated, service_role;

-- The billable time no invoice has billed, by how long ago it was worked on
-- as_of (today by default), valued at its rate: 0 to 30, 31 to 60, 61 to 90
-- and more than 90 days.
create or replace function "better_supabase"."project_unbilled_ageing"(project_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_as_of date := coalesce(project_unbilled_ageing.as_of, current_date);
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_unbilled_ageing.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
    open as (
      select s.seconds, s.rate, s.rate_currency,
        case when v_as_of - s.started_on <= 30 then '0-30' when v_as_of - s.started_on <= 60 then '31-60'
          when v_as_of - s.started_on <= 90 then '61-90' else '90+' end as bucket
      from spent s where s.billable and not s.is_billed and s.started_on <= v_as_of
    )
    select jsonb_build_object(
      'projectId', v_project."id", 'asOf', v_as_of,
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
revoke execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) from public, anon;
grant execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) to authenticated, service_role;

-- What billing the project now would charge: the unbilled billable time per
-- person and rate, with the totals per currency. The preview saves nothing.
create or replace function "better_supabase"."project_billing_preview"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_billing_preview.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
      'projectId', v_project."id",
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
revoke execute on function "better_supabase"."project_billing_preview"(uuid) from public, anon;
grant execute on function "better_supabase"."project_billing_preview"(uuid) to authenticated, service_role;

-- Sets how a project is billed: attrs is { method (fixed_price,
-- time_and_materials, hours_card, subscription or per_phase), hoursCardId, fee
-- (minor units), interval (monthly, quarterly or yearly), startsOn, endsOn }.
-- phases, for per_phase, replaces the phase fees: [{ label, amount }]. Needs
-- project_budgets.manage.
create or replace function "better_supabase"."save_project_billing_method"(tenant uuid, project_id uuid, attrs jsonb, phases jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(save_project_billing_method.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
  v_phase jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = save_project_billing_method.project_id and x."tenant_id" = save_project_billing_method.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  if save_project_billing_method.phases is not null and jsonb_typeof(save_project_billing_method.phases) <> 'array' then
    raise exception 'phases must be a list' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end if;
  begin
    insert into "better_supabase"."project_billing_methods" ("budget_id", "tenant_id", "method", "hours_card_id", "fee", "interval", "starts_on", "ends_on")
    values (v_budget."id", v_budget."tenant_id", v_a ->> 'method', (v_a ->> 'hoursCardId')::uuid, (v_a ->> 'fee')::bigint, v_a ->> 'interval', (v_a ->> 'startsOn')::date, (v_a ->> 'endsOn')::date)
    on conflict ("budget_id") do update set "method" = excluded."method", "hours_card_id" = excluded."hours_card_id", "fee" = excluded."fee",
      "interval" = excluded."interval", "starts_on" = excluded."starts_on", "ends_on" = excluded."ends_on", "updated_at" = now()
    returning * into v_row;
    if save_project_billing_method.phases is not null then
      if exists (select 1 from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id" and y."billed_at" is not null) then
        raise exception 'a billed phase cannot be replaced' using errcode = 'PT409', hint = 'PROJECT_PHASE_BILLED';
      end if;
      delete from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id";
      for v_phase in select value from jsonb_array_elements(save_project_billing_method.phases) loop
        insert into "better_supabase"."project_phase_fees" ("tenant_id", "budget_id", "position", "label", "amount")
        values (v_budget."tenant_id", v_budget."id", v_position, coalesce(v_phase ->> 'label', ''), (v_phase ->> 'amount')::bigint);
        v_position := v_position + 1;
      end loop;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or foreign_key_violation then
    raise exception 'the method is incomplete: subscription needs a fee, interval and start, hours_card needs a known card, and phases need a label and an amount' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's billing method with its phase fees, or null when none is set.
create or replace function "better_supabase"."get_project_billing_method"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = get_project_billing_method.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."project_billing_methods" x where x."budget_id" = v_budget."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_billing_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_billing_method"(uuid) to authenticated, service_role;

-- Marks a phase complete or billed: attrs is { complete, billed } as booleans.
-- Needs project_budgets.manage.
create or replace function "better_supabase"."update_project_phase"(phase_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a jsonb := coalesce(update_project_phase.attrs, '{}'::jsonb);
  v_row "better_supabase"."project_phase_fees"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_phase_fees" x where x."id" = update_project_phase.phase_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such phase you can read' using errcode = 'P0002', hint = 'PROJECT_PHASE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  begin
    update "better_supabase"."project_phase_fees" x set
      "completed_at" = case when v_a ? 'complete' then (case when (v_a ->> 'complete')::boolean then coalesce(x."completed_at", now()) end) else x."completed_at" end,
      "billed_at" = case when v_a ? 'billed' then (case when (v_a ->> 'billed')::boolean then coalesce(x."billed_at", now()) end) else x."billed_at" end
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or invalid_text_representation then
    raise exception 'a phase must be complete before it is billed' using errcode = '22023', hint = 'PROJECT_PHASE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'budgetId', v_row."budget_id", 'label', v_row."label", 'amount', v_row."amount"::text, 'completedAt', v_row."completed_at", 'billedAt', v_row."billed_at");
end;
$$;
revoke execute on function "better_supabase"."update_project_phase"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_project_phase"(uuid, jsonb) to authenticated, service_role;

-- Starts a change order on a project's budget: attrs is { title, kind
-- (addition or reduction), hours, amount (minor units), reason }. It is a draft
-- until submitted. Needs project_budgets.manage.
create or replace function "better_supabase"."create_change_order"(tenant uuid, project_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_change_order.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_change_orders"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = create_change_order.project_id and x."tenant_id" = create_change_order.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('change_order:' || v_budget."id"::text, 0));
  begin
    insert into "better_supabase"."project_change_orders" ("tenant_id", "budget_id", "number", "title", "kind", "hours", "amount", "reason", "created_by")
    values (v_budget."tenant_id", v_budget."id",
      coalesce((select max(y."number") from "better_supabase"."project_change_orders" y where y."budget_id" = v_budget."id"), 0) + 1,
      coalesce(v_a ->> 'title', ''), v_a ->> 'kind', coalesce((v_a ->> 'hours')::numeric, 0), coalesce((v_a ->> 'amount')::bigint, 0), v_a ->> 'reason', auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a change order has a title, a kind of addition or reduction and hours or an amount above zero' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
  end;
  perform "better_supabase".emit_event('change_order.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'budgetId', v_row."budget_id", 'kind', v_row."kind"), 'change-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/project-budgets');
  perform better_supabase.audit_event(
    event_type => 'change_order.created',
    category => 'billing',
    target_type => 'change_order',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'started a change order',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'budgetId', v_row."budget_id", 'kind', v_row."kind")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) to authenticated, service_role;

-- Moves a change order along: action is submit (draft to submitted), withdraw
-- (a draft or submitted one), approve or reject (a submitted one). An approved
-- change moves the budget; a decided one is final. Needs project_budgets.manage.
create or replace function "better_supabase"."decide_change_order"(change_id uuid, action text, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."project_change_orders"%rowtype;
  v_to text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_change_orders" x where x."id" = decide_change_order.change_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such change order you can read' using errcode = 'P0002', hint = 'BUDGET_CHANGE_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select k.t into v_to from (values
    ('submit', 'draft', 'submitted'), ('approve', 'submitted', 'approved'), ('reject', 'submitted', 'rejected'),
    ('withdraw', 'draft', 'withdrawn'), ('withdraw', 'submitted', 'withdrawn')) as k(a, f, t)
  where k.a = decide_change_order.action and k.f = v_row."status";
  if v_to is null then
    if decide_change_order.action not in ('submit', 'approve', 'reject', 'withdraw') then
      raise exception 'action is submit, approve, reject or withdraw' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
    end if;
    raise exception 'the change order is not in a state that action applies to' using errcode = 'PT409', hint = 'BUDGET_CHANGE_ORDER_STATE';
  end if;
  update "better_supabase"."project_change_orders" x set "status" = v_to,
    "submitted_at" = case when v_to = 'submitted' then now() else x."submitted_at" end,
    "decided_by" = case when v_to in ('approved', 'rejected') then auth.uid() else x."decided_by" end,
    "decided_at" = case when v_to in ('approved', 'rejected') then now() else x."decided_at" end,
    "decision_note" = case when v_to in ('approved', 'rejected') then decide_change_order.note else x."decision_note" end
  where x."id" = v_row."id" returning * into v_row;
  if v_to = 'submitted' then
    perform "better_supabase".emit_event('change_order.submitted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'budgetId', v_row."budget_id", 'kind', v_row."kind"), 'change-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/project-budgets');
  perform better_supabase.audit_event(
    event_type => 'change_order.submitted',
    category => 'billing',
    target_type => 'change_order',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'submitted a change order',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'budgetId', v_row."budget_id", 'kind', v_row."kind")
  );
  elsif v_to = 'approved' then
    perform "better_supabase".emit_event('change_order.approved', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'budgetId', v_row."budget_id", 'kind', v_row."kind"), 'change-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/project-budgets');
  perform better_supabase.audit_event(
    event_type => 'change_order.approved',
    category => 'billing',
    target_type => 'change_order',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'approved a change order',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'budgetId', v_row."budget_id", 'kind', v_row."kind")
  );
  elsif v_to = 'rejected' then
    perform "better_supabase".emit_event('change_order.rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'budgetId', v_row."budget_id", 'kind', v_row."kind"), 'change-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/project-budgets');
  perform better_supabase.audit_event(
    event_type => 'change_order.rejected',
    category => 'billing',
    target_type => 'change_order',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'rejected a change order',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'budgetId', v_row."budget_id", 'kind', v_row."kind")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."decide_change_order"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."decide_change_order"(uuid, text, text) to authenticated, service_role;

-- The change orders of a project's budget, oldest first. status narrows them.
create or replace function "better_supabase"."list_change_orders"(project_id uuid, status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = list_change_orders.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'budgetId', q."budget_id", 'number', q."number", 'title', q."title", 'kind', q."kind", 'hours', q."hours"::text, 'amount', q."amount"::text, 'reason', q."reason", 'status', q."status", 'submittedAt', q."submitted_at", 'decidedBy', q."decided_by", 'decidedAt', q."decided_at", 'decisionNote', q."decision_note", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."number"), '[]'::jsonb)
    from "better_supabase"."project_change_orders" q
    where q."budget_id" = v_budget."id" and (list_change_orders.status is null or q."status" = list_change_orders.status)
  );
end;
$$;
revoke execute on function "better_supabase"."list_change_orders"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_change_orders"(uuid, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."project_budgets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budgets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budgets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budgets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_billing_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_billing_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_billing_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_billing_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_phase_fees" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_phase_fees" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_phase_fees" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_phase_fees" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_change_orders" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_change_orders" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_change_orders" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_change_orders" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_budget_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budget_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budget_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budget_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "project_phase_fees_tenant_idx" on "better_supabase"."project_phase_fees" ("tenant_id");
create index "project_budget_lines_tenant_idx" on "better_supabase"."project_budget_lines" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."project_budgets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."project_billing_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What project-budgets declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_project_budgets"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"project-budgets","level":6,"operations":{"read":"project_budgets.read","manage":"project_budgets.manage"},"tables":[
  {"name":"better_supabase.project_budgets","table":"\"better_supabase\".\"project_budgets\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.project_billing_methods","table":"\"better_supabase\".\"project_billing_methods\"","tenant":"tenant_id"},
  {"name":"better_supabase.project_phase_fees","table":"\"better_supabase\".\"project_phase_fees\"","tenant":"tenant_id"},
  {"name":"better_supabase.project_change_orders","table":"\"better_supabase\".\"project_change_orders\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.project_budget_lines","table":"\"better_supabase\".\"project_budget_lines\"","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_project_budgets"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_project_budgets"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.project_budgets deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"project_budget","event_prefix":"project_budget"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block-data project-budgets
-- @bsb-hash sha256:9c5009c40951f3cf59a207824900c5b6570a4b022f838101bbd57a94859a555f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('project-budgets', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block project-budgets@1 managed
-- @bsb-hash sha256:592994d1f60cc34f8e10d9f64c4cbba5c7a24d81318734df8c25ef5fe2aa2f06
-- Hours and money budgets per project with lines per work item or person, actuals from time entries at the rate card's cost and from invoiced time, warn and stop thresholds, a profitability view with margin, unbilled work ageing and a billing preview.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Project budgets: hours and money per project with lines per work item or
-- person, actuals from time entries at the rate card's cost and from invoiced
-- time, warn and stop thresholds, a margin view, unbilled work ageing and a
-- billing preview. Nothing here posts on the ledger.

-- A project's budget: hours and money to spend, the share of each that warns
-- and the share that stops further time, and what to do on reaching them.
-- Money is minor units of the budget's currency (ADR 0037).
create table "app_private"."project_budgets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "project_id" uuid not null unique references "better_supabase"."projects" ("id") on delete cascade,
  "name" text not null default 'Budget' constraint bsb_project_budgets_name_check check (length("name") >= 1 and length("name") <= 200),
  "currency" char(3) not null constraint bsb_project_budgets_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "hours_budget" numeric constraint bsb_project_budgets_hours_budget_check check ("hours_budget" is null or "hours_budget" >= 0),
  "amount_budget" bigint constraint bsb_project_budgets_amount_budget_check check ("amount_budget" is null or "amount_budget" >= 0),
  -- Shares of the budget in basis points: 8000 is 80%.
  "warn_bps" integer not null default 8000 constraint bsb_project_budgets_warn_bps_check check ("warn_bps" >= 1 and "warn_bps" <= 100000),
  "stop_bps" integer not null default 10000 constraint bsb_project_budgets_stop_bps_check check ("stop_bps" >= 1 and "stop_bps" <= 100000),
  "mode" text not null default 'warn' constraint bsb_project_budgets_mode_check check ("mode" in ('ignore', 'warn', 'stop')),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_budgets_check check ("warn_bps" <= "stop_bps")
);
create index "project_budgets_tenant_idx" on "app_private"."project_budgets" ("tenant_id", "created_at" desc);
alter table "app_private"."project_budgets" enable row level security;
revoke all on "app_private"."project_budgets" from public, anon, authenticated;
grant select on "app_private"."project_budgets" to authenticated;
grant all on "app_private"."project_budgets" to service_role;
create policy bsb_project_budgets_read on "app_private"."project_budgets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A line of a budget: hours and money for one work item, or for one person
-- (a role). Lines are a breakdown the totals do not have to add up to.
create table "app_private"."project_budget_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "app_private"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_budget_lines_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_project_budget_lines_kind_check check ("kind" in ('task', 'role')),
  "label" text not null constraint bsb_project_budget_lines_label_check check (length("label") >= 1 and length("label") <= 200),
  "task_id" uuid,
  "user_id" uuid,
  "hours" numeric constraint bsb_project_budget_lines_hours_check check ("hours" is null or "hours" >= 0),
  "amount" bigint constraint bsb_project_budget_lines_amount_check check ("amount" is null or "amount" >= 0),
  unique ("budget_id", "position"),
  constraint bsb_project_budget_lines_check check (("kind" = 'task' and "task_id" is not null and "user_id" is null)
    or ("kind" = 'role' and "user_id" is not null and "task_id" is null))
);
alter table "app_private"."project_budget_lines" enable row level security;
revoke all on "app_private"."project_budget_lines" from public, anon, authenticated;
grant select on "app_private"."project_budget_lines" to authenticated;
grant all on "app_private"."project_budget_lines" to service_role;
create policy bsb_project_budget_lines_read on "app_private"."project_budget_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- How a project is billed, next to its budget: one row per budget.
create table "app_private"."project_billing_methods" (
  "budget_id" uuid primary key references "app_private"."project_budgets" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "method" text not null constraint bsb_project_billing_methods_method_check check ("method" in ('fixed_price', 'time_and_materials', 'hours_card', 'subscription', 'per_phase')),
  -- The prepaid card that pays for time under the hours_card method.
  "hours_card_id" uuid references "better_supabase"."hours_cards" ("id") on delete set null,
  -- The fee per period under the subscription method, in minor units.
  "fee" bigint constraint bsb_project_billing_methods_fee_check check ("fee" is null or "fee" >= 0),
  "interval" text constraint bsb_project_billing_methods_interval_check check ("interval" in ('monthly', 'quarterly', 'yearly')),
  "starts_on" date,
  "ends_on" date,
  "last_billed_period" date,
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_billing_methods_check check ("method" <> 'subscription' or ("fee" is not null and "interval" is not null and "starts_on" is not null)),
  constraint bsb_project_billing_methods_check1 check ("method" <> 'hours_card' or "hours_card_id" is not null)
);
create index "project_billing_methods_tenant_idx" on "app_private"."project_billing_methods" ("tenant_id");
create index "project_billing_methods_card_idx" on "app_private"."project_billing_methods" ("hours_card_id");
alter table "app_private"."project_billing_methods" enable row level security;
revoke all on "app_private"."project_billing_methods" from public, anon, authenticated;
grant select on "app_private"."project_billing_methods" to authenticated;
grant all on "app_private"."project_billing_methods" to service_role;
create policy bsb_project_billing_methods_read on "app_private"."project_billing_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A phase of a project billed on its own, under the per_phase method.
create table "app_private"."project_phase_fees" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "app_private"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_phase_fees_position_check check ("position" >= 0),
  "label" text not null constraint bsb_project_phase_fees_label_check check (length("label") >= 1 and length("label") <= 200),
  "amount" bigint not null constraint bsb_project_phase_fees_amount_check check ("amount" >= 0),
  "completed_at" timestamptz,
  "billed_at" timestamptz,
  unique ("budget_id", "position"),
  constraint bsb_project_phase_fees_check check ("billed_at" is null or "completed_at" is not null)
);
alter table "app_private"."project_phase_fees" enable row level security;
revoke all on "app_private"."project_phase_fees" from public, anon, authenticated;
grant select on "app_private"."project_phase_fees" to authenticated;
grant all on "app_private"."project_phase_fees" to service_role;
create policy bsb_project_phase_fees_read on "app_private"."project_phase_fees"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Extra work and reduced work (meer- en minderwerk) on a budget. A change is
-- a positive amount of hours and money in one direction; only an approved one
-- moves the budget.
create table "app_private"."project_change_orders" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "app_private"."project_budgets" ("id") on delete cascade,
  "number" integer not null constraint bsb_project_change_orders_number_check check ("number" > 0),
  "title" text not null constraint bsb_project_change_orders_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_project_change_orders_kind_check check ("kind" in ('addition', 'reduction')),
  "hours" numeric not null default 0 constraint bsb_project_change_orders_hours_check check ("hours" >= 0),
  "amount" bigint not null default 0 constraint bsb_project_change_orders_amount_check check ("amount" >= 0),
  "reason" text,
  "status" text not null default 'draft' constraint bsb_project_change_orders_status_check check ("status" in ('draft', 'submitted', 'approved', 'rejected', 'withdrawn')),
  "submitted_at" timestamptz,
  "decided_by" uuid,
  "decided_at" timestamptz,
  "decision_note" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("budget_id", "number"),
  constraint bsb_project_change_orders_check check ("hours" > 0 or "amount" > 0)
);
create index "project_change_orders_budget_idx" on "app_private"."project_change_orders" ("budget_id", "status");
create index "project_change_orders_tenant_idx" on "app_private"."project_change_orders" ("tenant_id");
alter table "app_private"."project_change_orders" enable row level security;
revoke all on "app_private"."project_change_orders" from public, anon, authenticated;
grant select on "app_private"."project_change_orders" to authenticated;
grant all on "app_private"."project_change_orders" to service_role;
create policy bsb_project_change_orders_read on "app_private"."project_change_orders"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Saves a project's budget, replacing the one it had. budget: { name,
-- currency, hoursBudget, amountBudget (minor units, text), warnBps, stopBps,
-- mode (ignore, warn or stop) }. lines: when given, replaces the budget's
-- lines: [{ kind (task or role), label, taskId or userId, hours, amount }].

create or replace function "app_private"."save_project_budget"(tenant uuid, project_id uuid, budget jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_project_budget.budget, '{}'::jsonb);
  v_project "better_supabase"."projects"%rowtype;
  v_row "app_private"."project_budgets"%rowtype;
  v_existed boolean;
  v_line jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_project_budget.tenant, 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select * into v_project from "better_supabase"."projects" x
    where x."id" = save_project_budget.project_id and x."tenant_id" = save_project_budget.tenant;
  if not found then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  if coalesce(v_input ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  if save_project_budget.lines is not null and jsonb_typeof(save_project_budget.lines) <> 'array' then
    raise exception 'lines must be a list' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  v_existed := exists (select 1 from "app_private"."project_budgets" x where x."project_id" = v_project."id");
  begin
    insert into "app_private"."project_budgets" ("tenant_id", "project_id", "name", "currency", "hours_budget", "amount_budget",
      "warn_bps", "stop_bps", "mode", "created_by")
    values (v_project."tenant_id", v_project."id", coalesce(nullif(trim(v_input ->> 'name'), ''), 'Budget'), v_input ->> 'currency',
      (v_input ->> 'hoursBudget')::numeric, (v_input ->> 'amountBudget')::bigint,
      coalesce((v_input ->> 'warnBps')::integer, 8000), coalesce((v_input ->> 'stopBps')::integer, 10000),
      coalesce(nullif(v_input ->> 'mode', ''), 'warn'), auth.uid())
    on conflict ("project_id") do update set
      "name" = excluded."name", "currency" = excluded."currency", "hours_budget" = excluded."hours_budget",
      "amount_budget" = excluded."amount_budget", "warn_bps" = excluded."warn_bps", "stop_bps" = excluded."stop_bps",
      "mode" = excluded."mode", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'hours, amounts and thresholds are zero or more, warn is not above stop, and mode is ignore, warn or stop' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end;
  if save_project_budget.lines is not null then
    delete from "app_private"."project_budget_lines" x where x."budget_id" = v_row."id";
    for v_line in select value from jsonb_array_elements(save_project_budget.lines) loop
      begin
        if coalesce(v_line ->> 'kind', '') = 'task' and not exists (
          select 1 from "better_supabase"."tasks" y
          where y."id" = (v_line ->> 'taskId')::uuid and y."tenant_id" = v_row."tenant_id"
        ) then
          raise exception 'the work item is unknown or not in this organization' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
        end if;
        insert into "app_private"."project_budget_lines" ("tenant_id", "budget_id", "position", "kind", "label", "task_id", "user_id", "hours", "amount")
        values (v_row."tenant_id", v_row."id", v_position, v_line ->> 'kind', coalesce(nullif(trim(v_line ->> 'label'), ''), ''),
          (v_line ->> 'taskId')::uuid, (v_line ->> 'userId')::uuid, (v_line ->> 'hours')::numeric, (v_line ->> 'amount')::bigint);
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
          raise exception 'a line is a task with a taskId or a role with a userId, has a label, and its hours and amount are zero or more' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  if v_existed then
    null;
  else
    null;
  end if;
  select * into v_row from "app_private"."project_budgets" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "app_private"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."save_project_budget"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."save_project_budget"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's budget with its lines.
create or replace function "app_private"."get_project_budget"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."project_budgets"%rowtype;
begin
  select * into v_row from "app_private"."project_budgets" x where x."project_id" = get_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "app_private"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."get_project_budget"(uuid) from public, anon;
grant execute on function "app_private"."get_project_budget"(uuid) to authenticated, service_role;

-- The budgets of an organization, newest first.
create or replace function "app_private"."list_project_budgets"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_project_budgets.tenant, 'project_budgets.read'), false)) then
    raise exception 'not allowed to read project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'projectId', x."project_id",
      'name', x."name", 'currency', x."currency", 'hoursBudget', x."hours_budget",
      'amountBudget', x."amount_budget"::text, 'warnBps', x."warn_bps", 'stopBps', x."stop_bps",
      'mode', x."mode", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "app_private"."project_budget_lines" y where y."budget_id" = x."id")) order by x."created_at" desc), '[]'::jsonb)
    from "app_private"."project_budgets" x where x."tenant_id" = list_project_budgets.tenant
  );
end;
$$;
revoke execute on function "app_private"."list_project_budgets"(uuid) from public, anon;
grant execute on function "app_private"."list_project_budgets"(uuid) to authenticated, service_role;

-- Removes a project's budget and its lines. Returns the budget it removed.
create or replace function "app_private"."delete_project_budget"(project_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."project_budgets"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."project_budgets" x where x."project_id" = delete_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "app_private"."project_budget_lines" y where y."budget_id" = v_row."id"));
  delete from "app_private"."project_budgets" x where x."id" = v_row."id";
  null;
  return v_result;
end;
$$;
revoke execute on function "app_private"."delete_project_budget"(uuid) from public, anon;
grant execute on function "app_private"."delete_project_budget"(uuid) to authenticated, service_role;

-- What a project has used against its budget, for the functions below, which
-- check access first. Hours count all finished time on the project and its
-- work items. Cost is the time at the rate card's cost in the budget's
-- currency; the time of another currency is counted in otherCurrencyHours.
-- extra_hours and extra_amount are work still to be logged.
create or replace function "app_private"."project_budget_figures"(project_id uuid, extra_hours numeric, extra_amount bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_budget "app_private"."project_budgets"%rowtype;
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
  select * into v_project from "better_supabase"."projects" x where x."id" = project_budget_figures.project_id;
  select * into v_budget from "app_private"."project_budgets" x where x."project_id" = project_budget_figures.project_id;
  v_has := found;
  with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
    'otherCurrencyHours', (select round(coalesce(sum(s.seconds) filter (where v_has and s.cost is not null and s.cost_currency <> v_budget."currency"), 0) / 3600.0, 2) from spent s),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billed', t.billed::text,
        'unbilled', t.unbilled::text, 'margin', (t.billed - t.cost)::text, 'forecastMargin', (t.billed + t.unbilled - t.cost)::text) order by t.currency), '[]'::jsonb)
      from (select m.currency, sum(m.cost)::bigint as cost, sum(m.billed)::bigint as billed, sum(m.unbilled)::bigint as unbilled
        from money m group by m.currency) t))
  into v_actual;
  v_hours := (v_actual ->> 'hours')::numeric;
  if v_has then
    v_cost := coalesce((select (t ->> 'cost')::bigint from jsonb_array_elements(v_actual -> 'totals') t where t ->> 'currency' = v_budget."currency"), 0);
    if coalesce(v_budget."hours_budget", 0) > 0 then
      v_hours_bps := round((v_hours + coalesce(project_budget_figures.extra_hours, 0)) * 10000 / v_budget."hours_budget");
    end if;
    if coalesce(v_budget."amount_budget", 0) > 0 then
      v_amount_bps := round((v_cost + coalesce(project_budget_figures.extra_amount, 0)) * 10000.0 / v_budget."amount_budget");
    end if;
    v_used := greatest(coalesce(v_hours_bps, 0), coalesce(v_amount_bps, 0));
    if v_used >= v_budget."stop_bps" then
      v_status := 'stop';
    elsif v_used >= v_budget."warn_bps" then
      v_status := 'warn';
    end if;
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  )
    select coalesce(jsonb_agg(jsonb_build_object('id', ln."id", 'kind', ln."kind", 'label', ln."label",
        'taskId', ln."task_id", 'userId', ln."user_id", 'hoursBudget', ln."hours", 'amountBudget', ln."amount"::text,
        'hours', round(coalesce(a.seconds, 0) / 3600.0, 2), 'cost', coalesce(a.cost, 0)::text) order by ln."position"), '[]'::jsonb)
    into v_lines
    from "app_private"."project_budget_lines" ln
    left join lateral (
      select sum(s.seconds) as seconds,
        sum(round(s.seconds / 3600.0 * s.cost)) filter (where s.cost is not null and s.cost_currency = v_budget."currency") as cost
      from spent s
      where (ln."kind" = 'task' and s.subject_type = 'task' and s.subject_id = ln."task_id"::text)
        or (ln."kind" = 'role' and s.user_id = ln."user_id")
    ) a on true
    where ln."budget_id" = v_budget."id";
  end if;
  return jsonb_build_object(
    'projectId', v_project."id",
    'organizationId', v_project."tenant_id",
    'hours', v_actual -> 'hours',
    'uncostedHours', v_actual -> 'uncostedHours',
    'unratedHours', v_actual -> 'unratedHours',
    'otherCurrencyHours', v_actual -> 'otherCurrencyHours',
    'totals', v_actual -> 'totals',
    'budget', case when v_has then jsonb_build_object(
      'id', v_budget."id", 'name', v_budget."name", 'currency', v_budget."currency",
      'hoursBudget', v_budget."hours_budget", 'amountBudget', v_budget."amount_budget"::text,
      'warnBps', v_budget."warn_bps", 'stopBps', v_budget."stop_bps", 'mode', v_budget."mode") end,
    'hoursUsedBps', v_hours_bps,
    'amountUsedBps', v_amount_bps,
    'costUsed', case when v_has then v_cost::text end,
    'status', case when v_has then v_status else 'none' end,
    'lines', v_lines);
end;
$$;
revoke execute on function "app_private"."project_budget_figures"(uuid, numeric, bigint) from public, anon, authenticated;

-- A project's profitability: hours and cost against the budget, per line,
-- with the margin per currency. Margin is the time billed on invoices less
-- its cost; forecastMargin adds the billable time not yet billed at its rate.
create or replace function "app_private"."project_profitability"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_profitability.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return "app_private"."project_budget_figures"(v_project."id", 0, 0);
end;
$$;
revoke execute on function "app_private"."project_profitability"(uuid) from public, anon;
grant execute on function "app_private"."project_profitability"(uuid) to authenticated, service_role;

-- Whether logging more time stays inside the budget. Returns the figures with
-- extra_hours and extra_amount added. A project in stop mode that the work
-- would take to its stop threshold raises a conflict instead.
create or replace function "app_private"."check_project_budget"(project_id uuid, extra_hours numeric default 0, extra_amount bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_result jsonb;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = check_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  v_result := "app_private"."project_budget_figures"(v_project."id", check_project_budget.extra_hours, check_project_budget.extra_amount);
  if v_result #>> '{budget,mode}' = 'stop' and v_result ->> 'status' = 'stop' then
    raise exception 'the project budget is used up' using errcode = 'PT409', hint = 'PROJECT_BUDGET_STOPPED';
  end if;
  return v_result;
end;
$$;
revoke execute on function "app_private"."check_project_budget"(uuid, numeric, bigint) from public, anon;
grant execute on function "app_private"."check_project_budget"(uuid, numeric, bigint) to authenticated, service_role;

-- The billable time no invoice has billed, by how long ago it was worked on
-- as_of (today by default), valued at its rate: 0 to 30, 31 to 60, 61 to 90
-- and more than 90 days.
create or replace function "app_private"."project_unbilled_ageing"(project_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_as_of date := coalesce(project_unbilled_ageing.as_of, current_date);
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_unbilled_ageing.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
    open as (
      select s.seconds, s.rate, s.rate_currency,
        case when v_as_of - s.started_on <= 30 then '0-30' when v_as_of - s.started_on <= 60 then '31-60'
          when v_as_of - s.started_on <= 90 then '61-90' else '90+' end as bucket
      from spent s where s.billable and not s.is_billed and s.started_on <= v_as_of
    )
    select jsonb_build_object(
      'projectId', v_project."id", 'asOf', v_as_of,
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
revoke execute on function "app_private"."project_unbilled_ageing"(uuid, date) from public, anon;
grant execute on function "app_private"."project_unbilled_ageing"(uuid, date) to authenticated, service_role;

-- What billing the project now would charge: the unbilled billable time per
-- person and rate, with the totals per currency. The preview saves nothing.
create or replace function "app_private"."project_billing_preview"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_billing_preview.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
      'projectId', v_project."id",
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
revoke execute on function "app_private"."project_billing_preview"(uuid) from public, anon;
grant execute on function "app_private"."project_billing_preview"(uuid) to authenticated, service_role;

-- Sets how a project is billed: attrs is { method (fixed_price,
-- time_and_materials, hours_card, subscription or per_phase), hoursCardId, fee
-- (minor units), interval (monthly, quarterly or yearly), startsOn, endsOn }.
-- phases, for per_phase, replaces the phase fees: [{ label, amount }]. Needs
-- project_budgets.manage.
create or replace function "app_private"."save_project_billing_method"(tenant uuid, project_id uuid, attrs jsonb, phases jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(save_project_billing_method.attrs, '{}'::jsonb);
  v_budget "app_private"."project_budgets"%rowtype;
  v_row "app_private"."project_billing_methods"%rowtype;
  v_phase jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "app_private"."project_budgets" x where x."project_id" = save_project_billing_method.project_id and x."tenant_id" = save_project_billing_method.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  if save_project_billing_method.phases is not null and jsonb_typeof(save_project_billing_method.phases) <> 'array' then
    raise exception 'phases must be a list' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end if;
  begin
    insert into "app_private"."project_billing_methods" ("budget_id", "tenant_id", "method", "hours_card_id", "fee", "interval", "starts_on", "ends_on")
    values (v_budget."id", v_budget."tenant_id", v_a ->> 'method', (v_a ->> 'hoursCardId')::uuid, (v_a ->> 'fee')::bigint, v_a ->> 'interval', (v_a ->> 'startsOn')::date, (v_a ->> 'endsOn')::date)
    on conflict ("budget_id") do update set "method" = excluded."method", "hours_card_id" = excluded."hours_card_id", "fee" = excluded."fee",
      "interval" = excluded."interval", "starts_on" = excluded."starts_on", "ends_on" = excluded."ends_on", "updated_at" = now()
    returning * into v_row;
    if save_project_billing_method.phases is not null then
      if exists (select 1 from "app_private"."project_phase_fees" y where y."budget_id" = v_budget."id" and y."billed_at" is not null) then
        raise exception 'a billed phase cannot be replaced' using errcode = 'PT409', hint = 'PROJECT_PHASE_BILLED';
      end if;
      delete from "app_private"."project_phase_fees" y where y."budget_id" = v_budget."id";
      for v_phase in select value from jsonb_array_elements(save_project_billing_method.phases) loop
        insert into "app_private"."project_phase_fees" ("tenant_id", "budget_id", "position", "label", "amount")
        values (v_budget."tenant_id", v_budget."id", v_position, coalesce(v_phase ->> 'label', ''), (v_phase ->> 'amount')::bigint);
        v_position := v_position + 1;
      end loop;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or foreign_key_violation then
    raise exception 'the method is incomplete: subscription needs a fee, interval and start, hours_card needs a known card, and phases need a label and an amount' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "app_private"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "app_private"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's billing method with its phase fees, or null when none is set.
create or replace function "app_private"."get_project_billing_method"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "app_private"."project_budgets"%rowtype;
  v_row "app_private"."project_billing_methods"%rowtype;
begin
  select * into v_budget from "app_private"."project_budgets" x where x."project_id" = get_project_billing_method.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  select * into v_row from "app_private"."project_billing_methods" x where x."budget_id" = v_budget."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "app_private"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "app_private"."get_project_billing_method"(uuid) from public, anon;
grant execute on function "app_private"."get_project_billing_method"(uuid) to authenticated, service_role;

-- Marks a phase complete or billed: attrs is { complete, billed } as booleans.
-- Needs project_budgets.manage.
create or replace function "app_private"."update_project_phase"(phase_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a jsonb := coalesce(update_project_phase.attrs, '{}'::jsonb);
  v_row "app_private"."project_phase_fees"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."project_phase_fees" x where x."id" = update_project_phase.phase_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such phase you can read' using errcode = 'P0002', hint = 'PROJECT_PHASE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  begin
    update "app_private"."project_phase_fees" x set
      "completed_at" = case when v_a ? 'complete' then (case when (v_a ->> 'complete')::boolean then coalesce(x."completed_at", now()) end) else x."completed_at" end,
      "billed_at" = case when v_a ? 'billed' then (case when (v_a ->> 'billed')::boolean then coalesce(x."billed_at", now()) end) else x."billed_at" end
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or invalid_text_representation then
    raise exception 'a phase must be complete before it is billed' using errcode = '22023', hint = 'PROJECT_PHASE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'budgetId', v_row."budget_id", 'label', v_row."label", 'amount', v_row."amount"::text, 'completedAt', v_row."completed_at", 'billedAt', v_row."billed_at");
end;
$$;
revoke execute on function "app_private"."update_project_phase"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."update_project_phase"(uuid, jsonb) to authenticated, service_role;

-- Starts a change order on a project's budget: attrs is { title, kind
-- (addition or reduction), hours, amount (minor units), reason }. It is a draft
-- until submitted. Needs project_budgets.manage.
create or replace function "app_private"."create_change_order"(tenant uuid, project_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_change_order.attrs, '{}'::jsonb);
  v_budget "app_private"."project_budgets"%rowtype;
  v_row "app_private"."project_change_orders"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "app_private"."project_budgets" x where x."project_id" = create_change_order.project_id and x."tenant_id" = create_change_order.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('change_order:' || v_budget."id"::text, 0));
  begin
    insert into "app_private"."project_change_orders" ("tenant_id", "budget_id", "number", "title", "kind", "hours", "amount", "reason", "created_by")
    values (v_budget."tenant_id", v_budget."id",
      coalesce((select max(y."number") from "app_private"."project_change_orders" y where y."budget_id" = v_budget."id"), 0) + 1,
      coalesce(v_a ->> 'title', ''), v_a ->> 'kind', coalesce((v_a ->> 'hours')::numeric, 0), coalesce((v_a ->> 'amount')::bigint, 0), v_a ->> 'reason', auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a change order has a title, a kind of addition or reduction and hours or an amount above zero' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."create_change_order"(uuid, uuid, jsonb) from public, anon;
grant execute on function "app_private"."create_change_order"(uuid, uuid, jsonb) to authenticated, service_role;

-- Moves a change order along: action is submit (draft to submitted), withdraw
-- (a draft or submitted one), approve or reject (a submitted one). An approved
-- change moves the budget; a decided one is final. Needs project_budgets.manage.
create or replace function "app_private"."decide_change_order"(change_id uuid, action text, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."project_change_orders"%rowtype;
  v_to text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."project_change_orders" x where x."id" = decide_change_order.change_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such change order you can read' using errcode = 'P0002', hint = 'BUDGET_CHANGE_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select k.t into v_to from (values
    ('submit', 'draft', 'submitted'), ('approve', 'submitted', 'approved'), ('reject', 'submitted', 'rejected'),
    ('withdraw', 'draft', 'withdrawn'), ('withdraw', 'submitted', 'withdrawn')) as k(a, f, t)
  where k.a = decide_change_order.action and k.f = v_row."status";
  if v_to is null then
    if decide_change_order.action not in ('submit', 'approve', 'reject', 'withdraw') then
      raise exception 'action is submit, approve, reject or withdraw' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
    end if;
    raise exception 'the change order is not in a state that action applies to' using errcode = 'PT409', hint = 'BUDGET_CHANGE_ORDER_STATE';
  end if;
  update "app_private"."project_change_orders" x set "status" = v_to,
    "submitted_at" = case when v_to = 'submitted' then now() else x."submitted_at" end,
    "decided_by" = case when v_to in ('approved', 'rejected') then auth.uid() else x."decided_by" end,
    "decided_at" = case when v_to in ('approved', 'rejected') then now() else x."decided_at" end,
    "decision_note" = case when v_to in ('approved', 'rejected') then decide_change_order.note else x."decision_note" end
  where x."id" = v_row."id" returning * into v_row;
  if v_to = 'submitted' then
    null;
  elsif v_to = 'approved' then
    null;
  elsif v_to = 'rejected' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."decide_change_order"(uuid, text, text) from public, anon;
grant execute on function "app_private"."decide_change_order"(uuid, text, text) to authenticated, service_role;

-- The change orders of a project's budget, oldest first. status narrows them.
create or replace function "app_private"."list_change_orders"(project_id uuid, status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "app_private"."project_budgets"%rowtype;
begin
  select * into v_budget from "app_private"."project_budgets" x where x."project_id" = list_change_orders.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'budgetId', q."budget_id", 'number', q."number", 'title', q."title", 'kind', q."kind", 'hours', q."hours"::text, 'amount', q."amount"::text, 'reason', q."reason", 'status', q."status", 'submittedAt', q."submitted_at", 'decidedBy', q."decided_by", 'decidedAt', q."decided_at", 'decisionNote', q."decision_note", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."number"), '[]'::jsonb)
    from "app_private"."project_change_orders" q
    where q."budget_id" = v_budget."id" and (list_change_orders.status is null or q."status" = list_change_orders.status)
  );
end;
$$;
revoke execute on function "app_private"."list_change_orders"(uuid, text) from public, anon;
grant execute on function "app_private"."list_change_orders"(uuid, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."project_budgets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."project_budgets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."project_budgets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."project_budgets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."project_billing_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."project_billing_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."project_billing_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."project_billing_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."project_phase_fees" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."project_phase_fees" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."project_phase_fees" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."project_phase_fees" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."project_change_orders" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."project_change_orders" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."project_change_orders" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."project_change_orders" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."project_budget_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."project_budget_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."project_budget_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."project_budget_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "project_phase_fees_tenant_idx" on "app_private"."project_phase_fees" ("tenant_id");
create index "project_budget_lines_tenant_idx" on "app_private"."project_budget_lines" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."project_budgets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."project_billing_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What project-budgets declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_project_budgets"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"project-budgets","level":6,"operations":{"read":"project_budgets.read","manage":"project_budgets.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_project_budgets"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_project_budgets"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block-data project-budgets
-- @bsb-hash sha256:9c5009c40951f3cf59a207824900c5b6570a4b022f838101bbd57a94859a555f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('project-budgets', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block project-budgets@1 managed
-- @bsb-hash sha256:5a798a64f7e52794a4b5bf819dd480f7019680ef5973f0e011de4afb723fac6f
-- Hours and money budgets per project with lines per work item or person, actuals from time entries at the rate card's cost and from invoiced time, warn and stop thresholds, a profitability view with margin, unbilled work ageing and a billing preview.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Project budgets: hours and money per project with lines per work item or
-- person, actuals from time entries at the rate card's cost and from invoiced
-- time, warn and stop thresholds, a margin view, unbilled work ageing and a
-- billing preview. Nothing here posts on the ledger.

-- A project's budget: hours and money to spend, the share of each that warns
-- and the share that stops further time, and what to do on reaching them.
-- Money is minor units of the budget's currency (ADR 0037).
create table "better_supabase"."project_budgets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "project_id" uuid not null unique references "better_supabase"."projects" ("id") on delete cascade,
  "name" text not null default 'Budget' constraint bsb_project_budgets_name_check check (length("name") >= 1 and length("name") <= 200),
  "currency" char(3) not null constraint bsb_project_budgets_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "hours_budget" numeric constraint bsb_project_budgets_hours_budget_check check ("hours_budget" is null or "hours_budget" >= 0),
  "amount_budget" bigint constraint bsb_project_budgets_amount_budget_check check ("amount_budget" is null or "amount_budget" >= 0),
  -- Shares of the budget in basis points: 8000 is 80%.
  "warn_bps" integer not null default 8000 constraint bsb_project_budgets_warn_bps_check check ("warn_bps" >= 1 and "warn_bps" <= 100000),
  "stop_bps" integer not null default 10000 constraint bsb_project_budgets_stop_bps_check check ("stop_bps" >= 1 and "stop_bps" <= 100000),
  "mode" text not null default 'warn' constraint bsb_project_budgets_mode_check check ("mode" in ('ignore', 'warn', 'stop')),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_budgets_check check ("warn_bps" <= "stop_bps")
);
create index "project_budgets_tenant_idx" on "better_supabase"."project_budgets" ("tenant_id", "created_at" desc);
alter table "better_supabase"."project_budgets" enable row level security;
revoke all on "better_supabase"."project_budgets" from public, anon, authenticated;
grant select on "better_supabase"."project_budgets" to authenticated;
grant all on "better_supabase"."project_budgets" to service_role;
create policy bsb_project_budgets_read on "better_supabase"."project_budgets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A line of a budget: hours and money for one work item, or for one person
-- (a role). Lines are a breakdown the totals do not have to add up to.
create table "better_supabase"."project_budget_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_budget_lines_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_project_budget_lines_kind_check check ("kind" in ('task', 'role')),
  "label" text not null constraint bsb_project_budget_lines_label_check check (length("label") >= 1 and length("label") <= 200),
  "task_id" uuid,
  "user_id" uuid,
  "hours" numeric constraint bsb_project_budget_lines_hours_check check ("hours" is null or "hours" >= 0),
  "amount" bigint constraint bsb_project_budget_lines_amount_check check ("amount" is null or "amount" >= 0),
  unique ("budget_id", "position"),
  constraint bsb_project_budget_lines_check check (("kind" = 'task' and "task_id" is not null and "user_id" is null)
    or ("kind" = 'role' and "user_id" is not null and "task_id" is null))
);
alter table "better_supabase"."project_budget_lines" enable row level security;
revoke all on "better_supabase"."project_budget_lines" from public, anon, authenticated;
grant select on "better_supabase"."project_budget_lines" to authenticated;
grant all on "better_supabase"."project_budget_lines" to service_role;
create policy bsb_project_budget_lines_read on "better_supabase"."project_budget_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- How a project is billed, next to its budget: one row per budget.
create table "better_supabase"."project_billing_methods" (
  "budget_id" uuid primary key references "better_supabase"."project_budgets" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "method" text not null constraint bsb_project_billing_methods_method_check check ("method" in ('fixed_price', 'time_and_materials', 'hours_card', 'subscription', 'per_phase')),
  -- The prepaid card that pays for time under the hours_card method.
  "hours_card_id" uuid references "better_supabase"."hours_cards" ("id") on delete set null,
  -- The fee per period under the subscription method, in minor units.
  "fee" bigint constraint bsb_project_billing_methods_fee_check check ("fee" is null or "fee" >= 0),
  "interval" text constraint bsb_project_billing_methods_interval_check check ("interval" in ('monthly', 'quarterly', 'yearly')),
  "starts_on" date,
  "ends_on" date,
  "last_billed_period" date,
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_billing_methods_check check ("method" <> 'subscription' or ("fee" is not null and "interval" is not null and "starts_on" is not null)),
  constraint bsb_project_billing_methods_check1 check ("method" <> 'hours_card' or "hours_card_id" is not null)
);
create index "project_billing_methods_tenant_idx" on "better_supabase"."project_billing_methods" ("tenant_id");
create index "project_billing_methods_card_idx" on "better_supabase"."project_billing_methods" ("hours_card_id");
alter table "better_supabase"."project_billing_methods" enable row level security;
revoke all on "better_supabase"."project_billing_methods" from public, anon, authenticated;
grant select on "better_supabase"."project_billing_methods" to authenticated;
grant all on "better_supabase"."project_billing_methods" to service_role;
create policy bsb_project_billing_methods_read on "better_supabase"."project_billing_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A phase of a project billed on its own, under the per_phase method.
create table "better_supabase"."project_phase_fees" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_phase_fees_position_check check ("position" >= 0),
  "label" text not null constraint bsb_project_phase_fees_label_check check (length("label") >= 1 and length("label") <= 200),
  "amount" bigint not null constraint bsb_project_phase_fees_amount_check check ("amount" >= 0),
  "completed_at" timestamptz,
  "billed_at" timestamptz,
  unique ("budget_id", "position"),
  constraint bsb_project_phase_fees_check check ("billed_at" is null or "completed_at" is not null)
);
alter table "better_supabase"."project_phase_fees" enable row level security;
revoke all on "better_supabase"."project_phase_fees" from public, anon, authenticated;
grant select on "better_supabase"."project_phase_fees" to authenticated;
grant all on "better_supabase"."project_phase_fees" to service_role;
create policy bsb_project_phase_fees_read on "better_supabase"."project_phase_fees"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Extra work and reduced work (meer- en minderwerk) on a budget. A change is
-- a positive amount of hours and money in one direction; only an approved one
-- moves the budget.
create table "better_supabase"."project_change_orders" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "number" integer not null constraint bsb_project_change_orders_number_check check ("number" > 0),
  "title" text not null constraint bsb_project_change_orders_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_project_change_orders_kind_check check ("kind" in ('addition', 'reduction')),
  "hours" numeric not null default 0 constraint bsb_project_change_orders_hours_check check ("hours" >= 0),
  "amount" bigint not null default 0 constraint bsb_project_change_orders_amount_check check ("amount" >= 0),
  "reason" text,
  "status" text not null default 'draft' constraint bsb_project_change_orders_status_check check ("status" in ('draft', 'submitted', 'approved', 'rejected', 'withdrawn')),
  "submitted_at" timestamptz,
  "decided_by" uuid,
  "decided_at" timestamptz,
  "decision_note" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("budget_id", "number"),
  constraint bsb_project_change_orders_check check ("hours" > 0 or "amount" > 0)
);
create index "project_change_orders_budget_idx" on "better_supabase"."project_change_orders" ("budget_id", "status");
create index "project_change_orders_tenant_idx" on "better_supabase"."project_change_orders" ("tenant_id");
alter table "better_supabase"."project_change_orders" enable row level security;
revoke all on "better_supabase"."project_change_orders" from public, anon, authenticated;
grant select on "better_supabase"."project_change_orders" to authenticated;
grant all on "better_supabase"."project_change_orders" to service_role;
create policy bsb_project_change_orders_read on "better_supabase"."project_change_orders"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Saves a project's budget, replacing the one it had. budget: { name,
-- currency, hoursBudget, amountBudget (minor units, text), warnBps, stopBps,
-- mode (ignore, warn or stop) }. lines: when given, replaces the budget's
-- lines: [{ kind (task or role), label, taskId or userId, hours, amount }].

create or replace function "better_supabase"."save_project_budget"(tenant uuid, project_id uuid, budget jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_project_budget.budget, '{}'::jsonb);
  v_project "better_supabase"."projects"%rowtype;
  v_row "better_supabase"."project_budgets"%rowtype;
  v_existed boolean;
  v_line jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_project_budget.tenant, 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select * into v_project from "better_supabase"."projects" x
    where x."id" = save_project_budget.project_id and x."tenant_id" = save_project_budget.tenant;
  if not found then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  if coalesce(v_input ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  if save_project_budget.lines is not null and jsonb_typeof(save_project_budget.lines) <> 'array' then
    raise exception 'lines must be a list' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  v_existed := exists (select 1 from "better_supabase"."project_budgets" x where x."project_id" = v_project."id");
  begin
    insert into "better_supabase"."project_budgets" ("tenant_id", "project_id", "name", "currency", "hours_budget", "amount_budget",
      "warn_bps", "stop_bps", "mode", "created_by")
    values (v_project."tenant_id", v_project."id", coalesce(nullif(trim(v_input ->> 'name'), ''), 'Budget'), v_input ->> 'currency',
      (v_input ->> 'hoursBudget')::numeric, (v_input ->> 'amountBudget')::bigint,
      coalesce((v_input ->> 'warnBps')::integer, 8000), coalesce((v_input ->> 'stopBps')::integer, 10000),
      coalesce(nullif(v_input ->> 'mode', ''), 'warn'), auth.uid())
    on conflict ("project_id") do update set
      "name" = excluded."name", "currency" = excluded."currency", "hours_budget" = excluded."hours_budget",
      "amount_budget" = excluded."amount_budget", "warn_bps" = excluded."warn_bps", "stop_bps" = excluded."stop_bps",
      "mode" = excluded."mode", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'hours, amounts and thresholds are zero or more, warn is not above stop, and mode is ignore, warn or stop' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end;
  if save_project_budget.lines is not null then
    delete from "better_supabase"."project_budget_lines" x where x."budget_id" = v_row."id";
    for v_line in select value from jsonb_array_elements(save_project_budget.lines) loop
      begin
        if coalesce(v_line ->> 'kind', '') = 'task' and not exists (
          select 1 from "better_supabase"."tasks" y
          where y."id" = (v_line ->> 'taskId')::uuid and y."tenant_id" = v_row."tenant_id"
        ) then
          raise exception 'the work item is unknown or not in this organization' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
        end if;
        insert into "better_supabase"."project_budget_lines" ("tenant_id", "budget_id", "position", "kind", "label", "task_id", "user_id", "hours", "amount")
        values (v_row."tenant_id", v_row."id", v_position, v_line ->> 'kind', coalesce(nullif(trim(v_line ->> 'label'), ''), ''),
          (v_line ->> 'taskId')::uuid, (v_line ->> 'userId')::uuid, (v_line ->> 'hours')::numeric, (v_line ->> 'amount')::bigint);
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
          raise exception 'a line is a task with a taskId or a role with a userId, has a label, and its hours and amount are zero or more' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  if v_existed then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's budget with its lines.
create or replace function "better_supabase"."get_project_budget"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = get_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_budget"(uuid) to authenticated, service_role;

-- The budgets of an organization, newest first.
create or replace function "better_supabase"."list_project_budgets"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_project_budgets.tenant, 'project_budgets.read'), false)) then
    raise exception 'not allowed to read project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'projectId', x."project_id",
      'name', x."name", 'currency', x."currency", 'hoursBudget', x."hours_budget",
      'amountBudget', x."amount_budget"::text, 'warnBps', x."warn_bps", 'stopBps', x."stop_bps",
      'mode', x."mode", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = x."id")) order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."project_budgets" x where x."tenant_id" = list_project_budgets.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_project_budgets"(uuid) from public, anon;
grant execute on function "better_supabase"."list_project_budgets"(uuid) to authenticated, service_role;

-- Removes a project's budget and its lines. Returns the budget it removed.
create or replace function "better_supabase"."delete_project_budget"(project_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = delete_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
  delete from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  null;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_project_budget"(uuid) to authenticated, service_role;

-- What a project has used against its budget, for the functions below, which
-- check access first. Hours count all finished time on the project and its
-- work items. Cost is the time at the rate card's cost in the budget's
-- currency; the time of another currency is counted in otherCurrencyHours.
-- extra_hours and extra_amount are work still to be logged.
create or replace function "better_supabase"."project_budget_figures"(project_id uuid, extra_hours numeric, extra_amount bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_budget "better_supabase"."project_budgets"%rowtype;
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
  select * into v_project from "better_supabase"."projects" x where x."id" = project_budget_figures.project_id;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = project_budget_figures.project_id;
  v_has := found;
  with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
    'otherCurrencyHours', (select round(coalesce(sum(s.seconds) filter (where v_has and s.cost is not null and s.cost_currency <> v_budget."currency"), 0) / 3600.0, 2) from spent s),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billed', t.billed::text,
        'unbilled', t.unbilled::text, 'margin', (t.billed - t.cost)::text, 'forecastMargin', (t.billed + t.unbilled - t.cost)::text) order by t.currency), '[]'::jsonb)
      from (select m.currency, sum(m.cost)::bigint as cost, sum(m.billed)::bigint as billed, sum(m.unbilled)::bigint as unbilled
        from money m group by m.currency) t))
  into v_actual;
  v_hours := (v_actual ->> 'hours')::numeric;
  if v_has then
    v_cost := coalesce((select (t ->> 'cost')::bigint from jsonb_array_elements(v_actual -> 'totals') t where t ->> 'currency' = v_budget."currency"), 0);
    if coalesce(v_budget."hours_budget", 0) > 0 then
      v_hours_bps := round((v_hours + coalesce(project_budget_figures.extra_hours, 0)) * 10000 / v_budget."hours_budget");
    end if;
    if coalesce(v_budget."amount_budget", 0) > 0 then
      v_amount_bps := round((v_cost + coalesce(project_budget_figures.extra_amount, 0)) * 10000.0 / v_budget."amount_budget");
    end if;
    v_used := greatest(coalesce(v_hours_bps, 0), coalesce(v_amount_bps, 0));
    if v_used >= v_budget."stop_bps" then
      v_status := 'stop';
    elsif v_used >= v_budget."warn_bps" then
      v_status := 'warn';
    end if;
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  )
    select coalesce(jsonb_agg(jsonb_build_object('id', ln."id", 'kind', ln."kind", 'label', ln."label",
        'taskId', ln."task_id", 'userId', ln."user_id", 'hoursBudget', ln."hours", 'amountBudget', ln."amount"::text,
        'hours', round(coalesce(a.seconds, 0) / 3600.0, 2), 'cost', coalesce(a.cost, 0)::text) order by ln."position"), '[]'::jsonb)
    into v_lines
    from "better_supabase"."project_budget_lines" ln
    left join lateral (
      select sum(s.seconds) as seconds,
        sum(round(s.seconds / 3600.0 * s.cost)) filter (where s.cost is not null and s.cost_currency = v_budget."currency") as cost
      from spent s
      where (ln."kind" = 'task' and s.subject_type = 'task' and s.subject_id = ln."task_id"::text)
        or (ln."kind" = 'role' and s.user_id = ln."user_id")
    ) a on true
    where ln."budget_id" = v_budget."id";
  end if;
  return jsonb_build_object(
    'projectId', v_project."id",
    'organizationId', v_project."tenant_id",
    'hours', v_actual -> 'hours',
    'uncostedHours', v_actual -> 'uncostedHours',
    'unratedHours', v_actual -> 'unratedHours',
    'otherCurrencyHours', v_actual -> 'otherCurrencyHours',
    'totals', v_actual -> 'totals',
    'budget', case when v_has then jsonb_build_object(
      'id', v_budget."id", 'name', v_budget."name", 'currency', v_budget."currency",
      'hoursBudget', v_budget."hours_budget", 'amountBudget', v_budget."amount_budget"::text,
      'warnBps', v_budget."warn_bps", 'stopBps', v_budget."stop_bps", 'mode', v_budget."mode") end,
    'hoursUsedBps', v_hours_bps,
    'amountUsedBps', v_amount_bps,
    'costUsed', case when v_has then v_cost::text end,
    'status', case when v_has then v_status else 'none' end,
    'lines', v_lines);
end;
$$;
revoke execute on function "better_supabase"."project_budget_figures"(uuid, numeric, bigint) from public, anon, authenticated;

-- A project's profitability: hours and cost against the budget, per line,
-- with the margin per currency. Margin is the time billed on invoices less
-- its cost; forecastMargin adds the billable time not yet billed at its rate.
create or replace function "better_supabase"."project_profitability"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_profitability.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return "better_supabase"."project_budget_figures"(v_project."id", 0, 0);
end;
$$;
revoke execute on function "better_supabase"."project_profitability"(uuid) from public, anon;
grant execute on function "better_supabase"."project_profitability"(uuid) to authenticated, service_role;

-- Whether logging more time stays inside the budget. Returns the figures with
-- extra_hours and extra_amount added. A project in stop mode that the work
-- would take to its stop threshold raises a conflict instead.
create or replace function "better_supabase"."check_project_budget"(project_id uuid, extra_hours numeric default 0, extra_amount bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_result jsonb;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = check_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  v_result := "better_supabase"."project_budget_figures"(v_project."id", check_project_budget.extra_hours, check_project_budget.extra_amount);
  if v_result #>> '{budget,mode}' = 'stop' and v_result ->> 'status' = 'stop' then
    raise exception 'the project budget is used up' using errcode = 'PT409', hint = 'PROJECT_BUDGET_STOPPED';
  end if;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) to authenticated, service_role;

-- The billable time no invoice has billed, by how long ago it was worked on
-- as_of (today by default), valued at its rate: 0 to 30, 31 to 60, 61 to 90
-- and more than 90 days.
create or replace function "better_supabase"."project_unbilled_ageing"(project_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_as_of date := coalesce(project_unbilled_ageing.as_of, current_date);
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_unbilled_ageing.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
    open as (
      select s.seconds, s.rate, s.rate_currency,
        case when v_as_of - s.started_on <= 30 then '0-30' when v_as_of - s.started_on <= 60 then '31-60'
          when v_as_of - s.started_on <= 90 then '61-90' else '90+' end as bucket
      from spent s where s.billable and not s.is_billed and s.started_on <= v_as_of
    )
    select jsonb_build_object(
      'projectId', v_project."id", 'asOf', v_as_of,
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
revoke execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) from public, anon;
grant execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) to authenticated, service_role;

-- What billing the project now would charge: the unbilled billable time per
-- person and rate, with the totals per currency. The preview saves nothing.
create or replace function "better_supabase"."project_billing_preview"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_billing_preview.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
      'projectId', v_project."id",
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
revoke execute on function "better_supabase"."project_billing_preview"(uuid) from public, anon;
grant execute on function "better_supabase"."project_billing_preview"(uuid) to authenticated, service_role;

-- Sets how a project is billed: attrs is { method (fixed_price,
-- time_and_materials, hours_card, subscription or per_phase), hoursCardId, fee
-- (minor units), interval (monthly, quarterly or yearly), startsOn, endsOn }.
-- phases, for per_phase, replaces the phase fees: [{ label, amount }]. Needs
-- project_budgets.manage.
create or replace function "better_supabase"."save_project_billing_method"(tenant uuid, project_id uuid, attrs jsonb, phases jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(save_project_billing_method.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
  v_phase jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = save_project_billing_method.project_id and x."tenant_id" = save_project_billing_method.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  if save_project_billing_method.phases is not null and jsonb_typeof(save_project_billing_method.phases) <> 'array' then
    raise exception 'phases must be a list' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end if;
  begin
    insert into "better_supabase"."project_billing_methods" ("budget_id", "tenant_id", "method", "hours_card_id", "fee", "interval", "starts_on", "ends_on")
    values (v_budget."id", v_budget."tenant_id", v_a ->> 'method', (v_a ->> 'hoursCardId')::uuid, (v_a ->> 'fee')::bigint, v_a ->> 'interval', (v_a ->> 'startsOn')::date, (v_a ->> 'endsOn')::date)
    on conflict ("budget_id") do update set "method" = excluded."method", "hours_card_id" = excluded."hours_card_id", "fee" = excluded."fee",
      "interval" = excluded."interval", "starts_on" = excluded."starts_on", "ends_on" = excluded."ends_on", "updated_at" = now()
    returning * into v_row;
    if save_project_billing_method.phases is not null then
      if exists (select 1 from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id" and y."billed_at" is not null) then
        raise exception 'a billed phase cannot be replaced' using errcode = 'PT409', hint = 'PROJECT_PHASE_BILLED';
      end if;
      delete from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id";
      for v_phase in select value from jsonb_array_elements(save_project_billing_method.phases) loop
        insert into "better_supabase"."project_phase_fees" ("tenant_id", "budget_id", "position", "label", "amount")
        values (v_budget."tenant_id", v_budget."id", v_position, coalesce(v_phase ->> 'label', ''), (v_phase ->> 'amount')::bigint);
        v_position := v_position + 1;
      end loop;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or foreign_key_violation then
    raise exception 'the method is incomplete: subscription needs a fee, interval and start, hours_card needs a known card, and phases need a label and an amount' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's billing method with its phase fees, or null when none is set.
create or replace function "better_supabase"."get_project_billing_method"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = get_project_billing_method.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."project_billing_methods" x where x."budget_id" = v_budget."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_billing_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_billing_method"(uuid) to authenticated, service_role;

-- Marks a phase complete or billed: attrs is { complete, billed } as booleans.
-- Needs project_budgets.manage.
create or replace function "better_supabase"."update_project_phase"(phase_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a jsonb := coalesce(update_project_phase.attrs, '{}'::jsonb);
  v_row "better_supabase"."project_phase_fees"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_phase_fees" x where x."id" = update_project_phase.phase_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such phase you can read' using errcode = 'P0002', hint = 'PROJECT_PHASE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  begin
    update "better_supabase"."project_phase_fees" x set
      "completed_at" = case when v_a ? 'complete' then (case when (v_a ->> 'complete')::boolean then coalesce(x."completed_at", now()) end) else x."completed_at" end,
      "billed_at" = case when v_a ? 'billed' then (case when (v_a ->> 'billed')::boolean then coalesce(x."billed_at", now()) end) else x."billed_at" end
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or invalid_text_representation then
    raise exception 'a phase must be complete before it is billed' using errcode = '22023', hint = 'PROJECT_PHASE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'budgetId', v_row."budget_id", 'label', v_row."label", 'amount', v_row."amount"::text, 'completedAt', v_row."completed_at", 'billedAt', v_row."billed_at");
end;
$$;
revoke execute on function "better_supabase"."update_project_phase"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_project_phase"(uuid, jsonb) to authenticated, service_role;

-- Starts a change order on a project's budget: attrs is { title, kind
-- (addition or reduction), hours, amount (minor units), reason }. It is a draft
-- until submitted. Needs project_budgets.manage.
create or replace function "better_supabase"."create_change_order"(tenant uuid, project_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_change_order.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_change_orders"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = create_change_order.project_id and x."tenant_id" = create_change_order.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('change_order:' || v_budget."id"::text, 0));
  begin
    insert into "better_supabase"."project_change_orders" ("tenant_id", "budget_id", "number", "title", "kind", "hours", "amount", "reason", "created_by")
    values (v_budget."tenant_id", v_budget."id",
      coalesce((select max(y."number") from "better_supabase"."project_change_orders" y where y."budget_id" = v_budget."id"), 0) + 1,
      coalesce(v_a ->> 'title', ''), v_a ->> 'kind', coalesce((v_a ->> 'hours')::numeric, 0), coalesce((v_a ->> 'amount')::bigint, 0), v_a ->> 'reason', auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a change order has a title, a kind of addition or reduction and hours or an amount above zero' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) to authenticated, service_role;

-- Moves a change order along: action is submit (draft to submitted), withdraw
-- (a draft or submitted one), approve or reject (a submitted one). An approved
-- change moves the budget; a decided one is final. Needs project_budgets.manage.
create or replace function "better_supabase"."decide_change_order"(change_id uuid, action text, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."project_change_orders"%rowtype;
  v_to text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_change_orders" x where x."id" = decide_change_order.change_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such change order you can read' using errcode = 'P0002', hint = 'BUDGET_CHANGE_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select k.t into v_to from (values
    ('submit', 'draft', 'submitted'), ('approve', 'submitted', 'approved'), ('reject', 'submitted', 'rejected'),
    ('withdraw', 'draft', 'withdrawn'), ('withdraw', 'submitted', 'withdrawn')) as k(a, f, t)
  where k.a = decide_change_order.action and k.f = v_row."status";
  if v_to is null then
    if decide_change_order.action not in ('submit', 'approve', 'reject', 'withdraw') then
      raise exception 'action is submit, approve, reject or withdraw' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
    end if;
    raise exception 'the change order is not in a state that action applies to' using errcode = 'PT409', hint = 'BUDGET_CHANGE_ORDER_STATE';
  end if;
  update "better_supabase"."project_change_orders" x set "status" = v_to,
    "submitted_at" = case when v_to = 'submitted' then now() else x."submitted_at" end,
    "decided_by" = case when v_to in ('approved', 'rejected') then auth.uid() else x."decided_by" end,
    "decided_at" = case when v_to in ('approved', 'rejected') then now() else x."decided_at" end,
    "decision_note" = case when v_to in ('approved', 'rejected') then decide_change_order.note else x."decision_note" end
  where x."id" = v_row."id" returning * into v_row;
  if v_to = 'submitted' then
    null;
  elsif v_to = 'approved' then
    null;
  elsif v_to = 'rejected' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."decide_change_order"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."decide_change_order"(uuid, text, text) to authenticated, service_role;

-- The change orders of a project's budget, oldest first. status narrows them.
create or replace function "better_supabase"."list_change_orders"(project_id uuid, status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = list_change_orders.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'budgetId', q."budget_id", 'number', q."number", 'title', q."title", 'kind', q."kind", 'hours', q."hours"::text, 'amount', q."amount"::text, 'reason', q."reason", 'status', q."status", 'submittedAt', q."submitted_at", 'decidedBy', q."decided_by", 'decidedAt', q."decided_at", 'decisionNote', q."decision_note", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."number"), '[]'::jsonb)
    from "better_supabase"."project_change_orders" q
    where q."budget_id" = v_budget."id" and (list_change_orders.status is null or q."status" = list_change_orders.status)
  );
end;
$$;
revoke execute on function "better_supabase"."list_change_orders"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_change_orders"(uuid, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."project_budgets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budgets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budgets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budgets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_billing_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_billing_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_billing_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_billing_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_phase_fees" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_phase_fees" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_phase_fees" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_phase_fees" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_change_orders" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_change_orders" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_change_orders" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_change_orders" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_budget_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budget_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budget_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budget_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "project_phase_fees_tenant_idx" on "better_supabase"."project_phase_fees" ("tenant_id");
create index "project_budget_lines_tenant_idx" on "better_supabase"."project_budget_lines" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."project_budgets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."project_billing_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What project-budgets declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_project_budgets"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"project-budgets","level":6,"operations":{"read":"project_budgets.read","manage":"project_budgets.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_project_budgets"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_project_budgets"() to service_role;

-- blocks.project-budgets.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."save_project_budget"(tenant uuid, project_id uuid, budget jsonb, lines jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_project_budget"($1, $2, $3, $4) $$;
revoke execute on function "api"."save_project_budget"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."save_project_budget"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."get_project_budget"(project_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_project_budget"($1) $$;
revoke execute on function "api"."get_project_budget"(uuid) from public, anon;
grant execute on function "api"."get_project_budget"(uuid) to authenticated, service_role;

create or replace function "api"."list_project_budgets"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_project_budgets"($1) $$;
revoke execute on function "api"."list_project_budgets"(uuid) from public, anon;
grant execute on function "api"."list_project_budgets"(uuid) to authenticated, service_role;

create or replace function "api"."delete_project_budget"(project_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_project_budget"($1) $$;
revoke execute on function "api"."delete_project_budget"(uuid) from public, anon;
grant execute on function "api"."delete_project_budget"(uuid) to authenticated, service_role;

create or replace function "api"."project_profitability"(project_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."project_profitability"($1) $$;
revoke execute on function "api"."project_profitability"(uuid) from public, anon;
grant execute on function "api"."project_profitability"(uuid) to authenticated, service_role;

create or replace function "api"."check_project_budget"(project_id uuid, extra_hours numeric default 0, extra_amount bigint default 0)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."check_project_budget"($1, $2, $3) $$;
revoke execute on function "api"."check_project_budget"(uuid, numeric, bigint) from public, anon;
grant execute on function "api"."check_project_budget"(uuid, numeric, bigint) to authenticated, service_role;

create or replace function "api"."project_unbilled_ageing"(project_id uuid, as_of date default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."project_unbilled_ageing"($1, $2) $$;
revoke execute on function "api"."project_unbilled_ageing"(uuid, date) from public, anon;
grant execute on function "api"."project_unbilled_ageing"(uuid, date) to authenticated, service_role;

create or replace function "api"."project_billing_preview"(project_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."project_billing_preview"($1) $$;
revoke execute on function "api"."project_billing_preview"(uuid) from public, anon;
grant execute on function "api"."project_billing_preview"(uuid) to authenticated, service_role;

create or replace function "api"."save_project_billing_method"(tenant uuid, project_id uuid, attrs jsonb, phases jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_project_billing_method"($1, $2, $3, $4) $$;
revoke execute on function "api"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."get_project_billing_method"(project_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_project_billing_method"($1) $$;
revoke execute on function "api"."get_project_billing_method"(uuid) from public, anon;
grant execute on function "api"."get_project_billing_method"(uuid) to authenticated, service_role;

create or replace function "api"."update_project_phase"(phase_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_project_phase"($1, $2) $$;
revoke execute on function "api"."update_project_phase"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_project_phase"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."create_change_order"(tenant uuid, project_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_change_order"($1, $2, $3) $$;
revoke execute on function "api"."create_change_order"(uuid, uuid, jsonb) from public, anon;
grant execute on function "api"."create_change_order"(uuid, uuid, jsonb) to authenticated, service_role;

create or replace function "api"."decide_change_order"(change_id uuid, action text, note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."decide_change_order"($1, $2, $3) $$;
revoke execute on function "api"."decide_change_order"(uuid, text, text) from public, anon;
grant execute on function "api"."decide_change_order"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."list_change_orders"(project_id uuid, status text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_change_orders"($1, $2) $$;
revoke execute on function "api"."list_change_orders"(uuid, text) from public, anon;
grant execute on function "api"."list_change_orders"(uuid, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block-data project-budgets
-- @bsb-hash sha256:9c5009c40951f3cf59a207824900c5b6570a4b022f838101bbd57a94859a555f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('project-budgets', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block project-budgets@1 managed
-- @bsb-hash sha256:9aaeabc24ce1a6fb42c3dc3f15f14df3b04cd11c014093e6b3903db629b40918
-- Hours and money budgets per project with lines per work item or person, actuals from time entries at the rate card's cost and from invoiced time, warn and stop thresholds, a profitability view with margin, unbilled work ageing and a billing preview.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Project budgets: hours and money per project with lines per work item or
-- person, actuals from time entries at the rate card's cost and from invoiced
-- time, warn and stop thresholds, a margin view, unbilled work ageing and a
-- billing preview. Nothing here posts on the ledger.

-- A project's budget: hours and money to spend, the share of each that warns
-- and the share that stops further time, and what to do on reaching them.
-- Money is minor units of the budget's currency (ADR 0037).
-- better_supabase.project_budgets is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."project_budgets" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."project_budgets" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."project_budgets" add column if not exists "project_id" uuid references "better_supabase"."projects" ("id") on delete cascade;
alter table "better_supabase"."project_budgets" add column if not exists "name" text not null default 'Budget' constraint bsb_project_budgets_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."project_budgets" add column if not exists "currency" char(3) constraint bsb_project_budgets_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."project_budgets" add column if not exists "hours_budget" numeric constraint bsb_project_budgets_hours_budget_check check ("hours_budget" is null or "hours_budget" >= 0);
alter table "better_supabase"."project_budgets" add column if not exists "amount_budget" bigint constraint bsb_project_budgets_amount_budget_check check ("amount_budget" is null or "amount_budget" >= 0);
alter table "better_supabase"."project_budgets" add column if not exists "warn_bps" integer not null default 8000 constraint bsb_project_budgets_warn_bps_check check ("warn_bps" >= 1 and "warn_bps" <= 100000);
alter table "better_supabase"."project_budgets" add column if not exists "stop_bps" integer not null default 10000 constraint bsb_project_budgets_stop_bps_check check ("stop_bps" >= 1 and "stop_bps" <= 100000);
alter table "better_supabase"."project_budgets" add column if not exists "mode" text not null default 'warn' constraint bsb_project_budgets_mode_check check ("mode" in ('ignore', 'warn', 'stop'));
alter table "better_supabase"."project_budgets" add column if not exists "created_by" uuid;
alter table "better_supabase"."project_budgets" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."project_budgets" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "project_budgets_id_idx" on "better_supabase"."project_budgets" ("id");
create index if not exists "project_budgets_project_id_idx" on "better_supabase"."project_budgets" ("project_id");
create index if not exists "project_budgets_tenant_idx" on "better_supabase"."project_budgets" ("tenant_id", "created_at" desc);
alter table "better_supabase"."project_budgets" enable row level security;
grant select on "better_supabase"."project_budgets" to authenticated;
grant all on "better_supabase"."project_budgets" to service_role;
create policy bsb_project_budgets_select on "better_supabase"."project_budgets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A line of a budget: hours and money for one work item, or for one person
-- (a role). Lines are a breakdown the totals do not have to add up to.
-- better_supabase.project_budget_lines is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."project_budget_lines" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."project_budget_lines" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."project_budget_lines" add column if not exists "budget_id" uuid references "better_supabase"."project_budgets" ("id") on delete cascade;
alter table "better_supabase"."project_budget_lines" add column if not exists "position" integer constraint bsb_project_budget_lines_position_check check ("position" >= 0);
alter table "better_supabase"."project_budget_lines" add column if not exists "kind" text constraint bsb_project_budget_lines_kind_check check ("kind" in ('task', 'role'));
alter table "better_supabase"."project_budget_lines" add column if not exists "label" text constraint bsb_project_budget_lines_label_check check (length("label") >= 1 and length("label") <= 200);
alter table "better_supabase"."project_budget_lines" add column if not exists "task_id" uuid;
alter table "better_supabase"."project_budget_lines" add column if not exists "user_id" uuid;
alter table "better_supabase"."project_budget_lines" add column if not exists "hours" numeric constraint bsb_project_budget_lines_hours_check check ("hours" is null or "hours" >= 0);
alter table "better_supabase"."project_budget_lines" add column if not exists "amount" bigint constraint bsb_project_budget_lines_amount_check check ("amount" is null or "amount" >= 0);
create index if not exists "project_budget_lines_id_idx" on "better_supabase"."project_budget_lines" ("id");
create index if not exists "project_budget_lines_budget_id_idx" on "better_supabase"."project_budget_lines" ("budget_id");
alter table "better_supabase"."project_budget_lines" enable row level security;
grant select on "better_supabase"."project_budget_lines" to authenticated;
grant all on "better_supabase"."project_budget_lines" to service_role;
create policy bsb_project_budget_lines_select on "better_supabase"."project_budget_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- How a project is billed, next to its budget: one row per budget.
-- better_supabase.project_billing_methods is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."project_billing_methods" add column if not exists "budget_id" uuid references "better_supabase"."project_budgets" ("id") on delete cascade;
alter table "better_supabase"."project_billing_methods" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."project_billing_methods" add column if not exists "method" text constraint bsb_project_billing_methods_method_check check ("method" in ('fixed_price', 'time_and_materials', 'hours_card', 'subscription', 'per_phase'));
alter table "better_supabase"."project_billing_methods" add column if not exists "hours_card_id" uuid references "better_supabase"."hours_cards" ("id") on delete set null;
alter table "better_supabase"."project_billing_methods" add column if not exists "fee" bigint constraint bsb_project_billing_methods_fee_check check ("fee" is null or "fee" >= 0);
alter table "better_supabase"."project_billing_methods" add column if not exists "interval" text constraint bsb_project_billing_methods_interval_check check ("interval" in ('monthly', 'quarterly', 'yearly'));
alter table "better_supabase"."project_billing_methods" add column if not exists "starts_on" date;
alter table "better_supabase"."project_billing_methods" add column if not exists "ends_on" date;
alter table "better_supabase"."project_billing_methods" add column if not exists "last_billed_period" date;
alter table "better_supabase"."project_billing_methods" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "project_billing_methods_budget_id_idx" on "better_supabase"."project_billing_methods" ("budget_id");
create index if not exists "project_billing_methods_tenant_idx" on "better_supabase"."project_billing_methods" ("tenant_id");
create index if not exists "project_billing_methods_card_idx" on "better_supabase"."project_billing_methods" ("hours_card_id");
alter table "better_supabase"."project_billing_methods" enable row level security;
grant select on "better_supabase"."project_billing_methods" to authenticated;
grant all on "better_supabase"."project_billing_methods" to service_role;
create policy bsb_project_billing_methods_select on "better_supabase"."project_billing_methods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A phase of a project billed on its own, under the per_phase method.
-- better_supabase.project_phase_fees is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."project_phase_fees" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."project_phase_fees" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."project_phase_fees" add column if not exists "budget_id" uuid references "better_supabase"."project_budgets" ("id") on delete cascade;
alter table "better_supabase"."project_phase_fees" add column if not exists "position" integer constraint bsb_project_phase_fees_position_check check ("position" >= 0);
alter table "better_supabase"."project_phase_fees" add column if not exists "label" text constraint bsb_project_phase_fees_label_check check (length("label") >= 1 and length("label") <= 200);
alter table "better_supabase"."project_phase_fees" add column if not exists "amount" bigint constraint bsb_project_phase_fees_amount_check check ("amount" >= 0);
alter table "better_supabase"."project_phase_fees" add column if not exists "completed_at" timestamptz;
alter table "better_supabase"."project_phase_fees" add column if not exists "billed_at" timestamptz;
create index if not exists "project_phase_fees_id_idx" on "better_supabase"."project_phase_fees" ("id");
create index if not exists "project_phase_fees_budget_id_idx" on "better_supabase"."project_phase_fees" ("budget_id");
alter table "better_supabase"."project_phase_fees" enable row level security;
grant select on "better_supabase"."project_phase_fees" to authenticated;
grant all on "better_supabase"."project_phase_fees" to service_role;
create policy bsb_project_phase_fees_select on "better_supabase"."project_phase_fees"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Extra work and reduced work (meer- en minderwerk) on a budget. A change is
-- a positive amount of hours and money in one direction; only an approved one
-- moves the budget.
-- better_supabase.project_change_orders is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."project_change_orders" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."project_change_orders" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."project_change_orders" add column if not exists "budget_id" uuid references "better_supabase"."project_budgets" ("id") on delete cascade;
alter table "better_supabase"."project_change_orders" add column if not exists "number" integer constraint bsb_project_change_orders_number_check check ("number" > 0);
alter table "better_supabase"."project_change_orders" add column if not exists "title" text constraint bsb_project_change_orders_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."project_change_orders" add column if not exists "kind" text constraint bsb_project_change_orders_kind_check check ("kind" in ('addition', 'reduction'));
alter table "better_supabase"."project_change_orders" add column if not exists "hours" numeric not null default 0 constraint bsb_project_change_orders_hours_check check ("hours" >= 0);
alter table "better_supabase"."project_change_orders" add column if not exists "amount" bigint not null default 0 constraint bsb_project_change_orders_amount_check check ("amount" >= 0);
alter table "better_supabase"."project_change_orders" add column if not exists "reason" text;
alter table "better_supabase"."project_change_orders" add column if not exists "status" text not null default 'draft' constraint bsb_project_change_orders_status_check check ("status" in ('draft', 'submitted', 'approved', 'rejected', 'withdrawn'));
alter table "better_supabase"."project_change_orders" add column if not exists "submitted_at" timestamptz;
alter table "better_supabase"."project_change_orders" add column if not exists "decided_by" uuid;
alter table "better_supabase"."project_change_orders" add column if not exists "decided_at" timestamptz;
alter table "better_supabase"."project_change_orders" add column if not exists "decision_note" text;
alter table "better_supabase"."project_change_orders" add column if not exists "created_by" uuid;
alter table "better_supabase"."project_change_orders" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "project_change_orders_id_idx" on "better_supabase"."project_change_orders" ("id");
create index if not exists "project_change_orders_budget_idx" on "better_supabase"."project_change_orders" ("budget_id", "status");
create index if not exists "project_change_orders_tenant_idx" on "better_supabase"."project_change_orders" ("tenant_id");
alter table "better_supabase"."project_change_orders" enable row level security;
grant select on "better_supabase"."project_change_orders" to authenticated;
grant all on "better_supabase"."project_change_orders" to service_role;
create policy bsb_project_change_orders_select on "better_supabase"."project_change_orders"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Saves a project's budget, replacing the one it had. budget: { name,
-- currency, hoursBudget, amountBudget (minor units, text), warnBps, stopBps,
-- mode (ignore, warn or stop) }. lines: when given, replaces the budget's
-- lines: [{ kind (task or role), label, taskId or userId, hours, amount }].

create or replace function "better_supabase"."save_project_budget"(tenant uuid, project_id uuid, budget jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_project_budget.budget, '{}'::jsonb);
  v_project "better_supabase"."projects"%rowtype;
  v_row "better_supabase"."project_budgets"%rowtype;
  v_existed boolean;
  v_line jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_project_budget.tenant, 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select * into v_project from "better_supabase"."projects" x
    where x."id" = save_project_budget.project_id and x."tenant_id" = save_project_budget.tenant;
  if not found then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  if coalesce(v_input ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  if save_project_budget.lines is not null and jsonb_typeof(save_project_budget.lines) <> 'array' then
    raise exception 'lines must be a list' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  v_existed := exists (select 1 from "better_supabase"."project_budgets" x where x."project_id" = v_project."id");
  begin
    insert into "better_supabase"."project_budgets" ("tenant_id", "project_id", "name", "currency", "hours_budget", "amount_budget",
      "warn_bps", "stop_bps", "mode", "created_by")
    values (v_project."tenant_id", v_project."id", coalesce(nullif(trim(v_input ->> 'name'), ''), 'Budget'), v_input ->> 'currency',
      (v_input ->> 'hoursBudget')::numeric, (v_input ->> 'amountBudget')::bigint,
      coalesce((v_input ->> 'warnBps')::integer, 8000), coalesce((v_input ->> 'stopBps')::integer, 10000),
      coalesce(nullif(v_input ->> 'mode', ''), 'warn'), auth.uid())
    on conflict ("project_id") do update set
      "name" = excluded."name", "currency" = excluded."currency", "hours_budget" = excluded."hours_budget",
      "amount_budget" = excluded."amount_budget", "warn_bps" = excluded."warn_bps", "stop_bps" = excluded."stop_bps",
      "mode" = excluded."mode", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'hours, amounts and thresholds are zero or more, warn is not above stop, and mode is ignore, warn or stop' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end;
  if save_project_budget.lines is not null then
    delete from "better_supabase"."project_budget_lines" x where x."budget_id" = v_row."id";
    for v_line in select value from jsonb_array_elements(save_project_budget.lines) loop
      begin
        if coalesce(v_line ->> 'kind', '') = 'task' and not exists (
          select 1 from "better_supabase"."tasks" y
          where y."id" = (v_line ->> 'taskId')::uuid and y."tenant_id" = v_row."tenant_id"
        ) then
          raise exception 'the work item is unknown or not in this organization' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
        end if;
        insert into "better_supabase"."project_budget_lines" ("tenant_id", "budget_id", "position", "kind", "label", "task_id", "user_id", "hours", "amount")
        values (v_row."tenant_id", v_row."id", v_position, v_line ->> 'kind', coalesce(nullif(trim(v_line ->> 'label'), ''), ''),
          (v_line ->> 'taskId')::uuid, (v_line ->> 'userId')::uuid, (v_line ->> 'hours')::numeric, (v_line ->> 'amount')::bigint);
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
          raise exception 'a line is a task with a taskId or a role with a userId, has a label, and its hours and amount are zero or more' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  if v_existed then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's budget with its lines.
create or replace function "better_supabase"."get_project_budget"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = get_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_budget"(uuid) to authenticated, service_role;

-- The budgets of an organization, newest first.
create or replace function "better_supabase"."list_project_budgets"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_project_budgets.tenant, 'project_budgets.read'), false)) then
    raise exception 'not allowed to read project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'projectId', x."project_id",
      'name', x."name", 'currency', x."currency", 'hoursBudget', x."hours_budget",
      'amountBudget', x."amount_budget"::text, 'warnBps', x."warn_bps", 'stopBps', x."stop_bps",
      'mode', x."mode", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = x."id")) order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."project_budgets" x where x."tenant_id" = list_project_budgets.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_project_budgets"(uuid) from public, anon;
grant execute on function "better_supabase"."list_project_budgets"(uuid) to authenticated, service_role;

-- Removes a project's budget and its lines. Returns the budget it removed.
create or replace function "better_supabase"."delete_project_budget"(project_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = delete_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
  delete from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  null;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_project_budget"(uuid) to authenticated, service_role;

-- What a project has used against its budget, for the functions below, which
-- check access first. Hours count all finished time on the project and its
-- work items. Cost is the time at the rate card's cost in the budget's
-- currency; the time of another currency is counted in otherCurrencyHours.
-- extra_hours and extra_amount are work still to be logged.
create or replace function "better_supabase"."project_budget_figures"(project_id uuid, extra_hours numeric, extra_amount bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_budget "better_supabase"."project_budgets"%rowtype;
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
  select * into v_project from "better_supabase"."projects" x where x."id" = project_budget_figures.project_id;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = project_budget_figures.project_id;
  v_has := found;
  with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
    'otherCurrencyHours', (select round(coalesce(sum(s.seconds) filter (where v_has and s.cost is not null and s.cost_currency <> v_budget."currency"), 0) / 3600.0, 2) from spent s),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billed', t.billed::text,
        'unbilled', t.unbilled::text, 'margin', (t.billed - t.cost)::text, 'forecastMargin', (t.billed + t.unbilled - t.cost)::text) order by t.currency), '[]'::jsonb)
      from (select m.currency, sum(m.cost)::bigint as cost, sum(m.billed)::bigint as billed, sum(m.unbilled)::bigint as unbilled
        from money m group by m.currency) t))
  into v_actual;
  v_hours := (v_actual ->> 'hours')::numeric;
  if v_has then
    v_cost := coalesce((select (t ->> 'cost')::bigint from jsonb_array_elements(v_actual -> 'totals') t where t ->> 'currency' = v_budget."currency"), 0);
    if coalesce(v_budget."hours_budget", 0) > 0 then
      v_hours_bps := round((v_hours + coalesce(project_budget_figures.extra_hours, 0)) * 10000 / v_budget."hours_budget");
    end if;
    if coalesce(v_budget."amount_budget", 0) > 0 then
      v_amount_bps := round((v_cost + coalesce(project_budget_figures.extra_amount, 0)) * 10000.0 / v_budget."amount_budget");
    end if;
    v_used := greatest(coalesce(v_hours_bps, 0), coalesce(v_amount_bps, 0));
    if v_used >= v_budget."stop_bps" then
      v_status := 'stop';
    elsif v_used >= v_budget."warn_bps" then
      v_status := 'warn';
    end if;
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  )
    select coalesce(jsonb_agg(jsonb_build_object('id', ln."id", 'kind', ln."kind", 'label', ln."label",
        'taskId', ln."task_id", 'userId', ln."user_id", 'hoursBudget', ln."hours", 'amountBudget', ln."amount"::text,
        'hours', round(coalesce(a.seconds, 0) / 3600.0, 2), 'cost', coalesce(a.cost, 0)::text) order by ln."position"), '[]'::jsonb)
    into v_lines
    from "better_supabase"."project_budget_lines" ln
    left join lateral (
      select sum(s.seconds) as seconds,
        sum(round(s.seconds / 3600.0 * s.cost)) filter (where s.cost is not null and s.cost_currency = v_budget."currency") as cost
      from spent s
      where (ln."kind" = 'task' and s.subject_type = 'task' and s.subject_id = ln."task_id"::text)
        or (ln."kind" = 'role' and s.user_id = ln."user_id")
    ) a on true
    where ln."budget_id" = v_budget."id";
  end if;
  return jsonb_build_object(
    'projectId', v_project."id",
    'organizationId', v_project."tenant_id",
    'hours', v_actual -> 'hours',
    'uncostedHours', v_actual -> 'uncostedHours',
    'unratedHours', v_actual -> 'unratedHours',
    'otherCurrencyHours', v_actual -> 'otherCurrencyHours',
    'totals', v_actual -> 'totals',
    'budget', case when v_has then jsonb_build_object(
      'id', v_budget."id", 'name', v_budget."name", 'currency', v_budget."currency",
      'hoursBudget', v_budget."hours_budget", 'amountBudget', v_budget."amount_budget"::text,
      'warnBps', v_budget."warn_bps", 'stopBps', v_budget."stop_bps", 'mode', v_budget."mode") end,
    'hoursUsedBps', v_hours_bps,
    'amountUsedBps', v_amount_bps,
    'costUsed', case when v_has then v_cost::text end,
    'status', case when v_has then v_status else 'none' end,
    'lines', v_lines);
end;
$$;
revoke execute on function "better_supabase"."project_budget_figures"(uuid, numeric, bigint) from public, anon, authenticated;

-- A project's profitability: hours and cost against the budget, per line,
-- with the margin per currency. Margin is the time billed on invoices less
-- its cost; forecastMargin adds the billable time not yet billed at its rate.
create or replace function "better_supabase"."project_profitability"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_profitability.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return "better_supabase"."project_budget_figures"(v_project."id", 0, 0);
end;
$$;
revoke execute on function "better_supabase"."project_profitability"(uuid) from public, anon;
grant execute on function "better_supabase"."project_profitability"(uuid) to authenticated, service_role;

-- Whether logging more time stays inside the budget. Returns the figures with
-- extra_hours and extra_amount added. A project in stop mode that the work
-- would take to its stop threshold raises a conflict instead.
create or replace function "better_supabase"."check_project_budget"(project_id uuid, extra_hours numeric default 0, extra_amount bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_result jsonb;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = check_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  v_result := "better_supabase"."project_budget_figures"(v_project."id", check_project_budget.extra_hours, check_project_budget.extra_amount);
  if v_result #>> '{budget,mode}' = 'stop' and v_result ->> 'status' = 'stop' then
    raise exception 'the project budget is used up' using errcode = 'PT409', hint = 'PROJECT_BUDGET_STOPPED';
  end if;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) to authenticated, service_role;

-- The billable time no invoice has billed, by how long ago it was worked on
-- as_of (today by default), valued at its rate: 0 to 30, 31 to 60, 61 to 90
-- and more than 90 days.
create or replace function "better_supabase"."project_unbilled_ageing"(project_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_as_of date := coalesce(project_unbilled_ageing.as_of, current_date);
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_unbilled_ageing.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
    open as (
      select s.seconds, s.rate, s.rate_currency,
        case when v_as_of - s.started_on <= 30 then '0-30' when v_as_of - s.started_on <= 60 then '31-60'
          when v_as_of - s.started_on <= 90 then '61-90' else '90+' end as bucket
      from spent s where s.billable and not s.is_billed and s.started_on <= v_as_of
    )
    select jsonb_build_object(
      'projectId', v_project."id", 'asOf', v_as_of,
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
revoke execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) from public, anon;
grant execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) to authenticated, service_role;

-- What billing the project now would charge: the unbilled billable time per
-- person and rate, with the totals per currency. The preview saves nothing.
create or replace function "better_supabase"."project_billing_preview"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_billing_preview.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
      'projectId', v_project."id",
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
revoke execute on function "better_supabase"."project_billing_preview"(uuid) from public, anon;
grant execute on function "better_supabase"."project_billing_preview"(uuid) to authenticated, service_role;

-- Sets how a project is billed: attrs is { method (fixed_price,
-- time_and_materials, hours_card, subscription or per_phase), hoursCardId, fee
-- (minor units), interval (monthly, quarterly or yearly), startsOn, endsOn }.
-- phases, for per_phase, replaces the phase fees: [{ label, amount }]. Needs
-- project_budgets.manage.
create or replace function "better_supabase"."save_project_billing_method"(tenant uuid, project_id uuid, attrs jsonb, phases jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(save_project_billing_method.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
  v_phase jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = save_project_billing_method.project_id and x."tenant_id" = save_project_billing_method.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  if save_project_billing_method.phases is not null and jsonb_typeof(save_project_billing_method.phases) <> 'array' then
    raise exception 'phases must be a list' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end if;
  begin
    insert into "better_supabase"."project_billing_methods" ("budget_id", "tenant_id", "method", "hours_card_id", "fee", "interval", "starts_on", "ends_on")
    values (v_budget."id", v_budget."tenant_id", v_a ->> 'method', (v_a ->> 'hoursCardId')::uuid, (v_a ->> 'fee')::bigint, v_a ->> 'interval', (v_a ->> 'startsOn')::date, (v_a ->> 'endsOn')::date)
    on conflict ("budget_id") do update set "method" = excluded."method", "hours_card_id" = excluded."hours_card_id", "fee" = excluded."fee",
      "interval" = excluded."interval", "starts_on" = excluded."starts_on", "ends_on" = excluded."ends_on", "updated_at" = now()
    returning * into v_row;
    if save_project_billing_method.phases is not null then
      if exists (select 1 from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id" and y."billed_at" is not null) then
        raise exception 'a billed phase cannot be replaced' using errcode = 'PT409', hint = 'PROJECT_PHASE_BILLED';
      end if;
      delete from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id";
      for v_phase in select value from jsonb_array_elements(save_project_billing_method.phases) loop
        insert into "better_supabase"."project_phase_fees" ("tenant_id", "budget_id", "position", "label", "amount")
        values (v_budget."tenant_id", v_budget."id", v_position, coalesce(v_phase ->> 'label', ''), (v_phase ->> 'amount')::bigint);
        v_position := v_position + 1;
      end loop;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or foreign_key_violation then
    raise exception 'the method is incomplete: subscription needs a fee, interval and start, hours_card needs a known card, and phases need a label and an amount' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's billing method with its phase fees, or null when none is set.
create or replace function "better_supabase"."get_project_billing_method"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = get_project_billing_method.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."project_billing_methods" x where x."budget_id" = v_budget."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."tenant_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_billing_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_billing_method"(uuid) to authenticated, service_role;

-- Marks a phase complete or billed: attrs is { complete, billed } as booleans.
-- Needs project_budgets.manage.
create or replace function "better_supabase"."update_project_phase"(phase_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a jsonb := coalesce(update_project_phase.attrs, '{}'::jsonb);
  v_row "better_supabase"."project_phase_fees"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_phase_fees" x where x."id" = update_project_phase.phase_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such phase you can read' using errcode = 'P0002', hint = 'PROJECT_PHASE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  begin
    update "better_supabase"."project_phase_fees" x set
      "completed_at" = case when v_a ? 'complete' then (case when (v_a ->> 'complete')::boolean then coalesce(x."completed_at", now()) end) else x."completed_at" end,
      "billed_at" = case when v_a ? 'billed' then (case when (v_a ->> 'billed')::boolean then coalesce(x."billed_at", now()) end) else x."billed_at" end
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or invalid_text_representation then
    raise exception 'a phase must be complete before it is billed' using errcode = '22023', hint = 'PROJECT_PHASE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'budgetId', v_row."budget_id", 'label', v_row."label", 'amount', v_row."amount"::text, 'completedAt', v_row."completed_at", 'billedAt', v_row."billed_at");
end;
$$;
revoke execute on function "better_supabase"."update_project_phase"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_project_phase"(uuid, jsonb) to authenticated, service_role;

-- Starts a change order on a project's budget: attrs is { title, kind
-- (addition or reduction), hours, amount (minor units), reason }. It is a draft
-- until submitted. Needs project_budgets.manage.
create or replace function "better_supabase"."create_change_order"(tenant uuid, project_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_change_order.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_change_orders"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = create_change_order.project_id and x."tenant_id" = create_change_order.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('change_order:' || v_budget."id"::text, 0));
  begin
    insert into "better_supabase"."project_change_orders" ("tenant_id", "budget_id", "number", "title", "kind", "hours", "amount", "reason", "created_by")
    values (v_budget."tenant_id", v_budget."id",
      coalesce((select max(y."number") from "better_supabase"."project_change_orders" y where y."budget_id" = v_budget."id"), 0) + 1,
      coalesce(v_a ->> 'title', ''), v_a ->> 'kind', coalesce((v_a ->> 'hours')::numeric, 0), coalesce((v_a ->> 'amount')::bigint, 0), v_a ->> 'reason', auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a change order has a title, a kind of addition or reduction and hours or an amount above zero' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) to authenticated, service_role;

-- Moves a change order along: action is submit (draft to submitted), withdraw
-- (a draft or submitted one), approve or reject (a submitted one). An approved
-- change moves the budget; a decided one is final. Needs project_budgets.manage.
create or replace function "better_supabase"."decide_change_order"(change_id uuid, action text, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."project_change_orders"%rowtype;
  v_to text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_change_orders" x where x."id" = decide_change_order.change_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'no such change order you can read' using errcode = 'P0002', hint = 'BUDGET_CHANGE_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select k.t into v_to from (values
    ('submit', 'draft', 'submitted'), ('approve', 'submitted', 'approved'), ('reject', 'submitted', 'rejected'),
    ('withdraw', 'draft', 'withdrawn'), ('withdraw', 'submitted', 'withdrawn')) as k(a, f, t)
  where k.a = decide_change_order.action and k.f = v_row."status";
  if v_to is null then
    if decide_change_order.action not in ('submit', 'approve', 'reject', 'withdraw') then
      raise exception 'action is submit, approve, reject or withdraw' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
    end if;
    raise exception 'the change order is not in a state that action applies to' using errcode = 'PT409', hint = 'BUDGET_CHANGE_ORDER_STATE';
  end if;
  update "better_supabase"."project_change_orders" x set "status" = v_to,
    "submitted_at" = case when v_to = 'submitted' then now() else x."submitted_at" end,
    "decided_by" = case when v_to in ('approved', 'rejected') then auth.uid() else x."decided_by" end,
    "decided_at" = case when v_to in ('approved', 'rejected') then now() else x."decided_at" end,
    "decision_note" = case when v_to in ('approved', 'rejected') then decide_change_order.note else x."decision_note" end
  where x."id" = v_row."id" returning * into v_row;
  if v_to = 'submitted' then
    null;
  elsif v_to = 'approved' then
    null;
  elsif v_to = 'rejected' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."decide_change_order"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."decide_change_order"(uuid, text, text) to authenticated, service_role;

-- The change orders of a project's budget, oldest first. status narrows them.
create or replace function "better_supabase"."list_change_orders"(project_id uuid, status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = list_change_orders.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."tenant_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'budgetId', q."budget_id", 'number', q."number", 'title', q."title", 'kind', q."kind", 'hours', q."hours"::text, 'amount', q."amount"::text, 'reason', q."reason", 'status', q."status", 'submittedAt', q."submitted_at", 'decidedBy', q."decided_by", 'decidedAt', q."decided_at", 'decisionNote', q."decision_note", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."number"), '[]'::jsonb)
    from "better_supabase"."project_change_orders" q
    where q."budget_id" = v_budget."id" and (list_change_orders.status is null or q."status" = list_change_orders.status)
  );
end;
$$;
revoke execute on function "better_supabase"."list_change_orders"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_change_orders"(uuid, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."project_budgets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budgets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budgets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budgets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_billing_methods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_billing_methods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_billing_methods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_billing_methods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_phase_fees" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_phase_fees" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_phase_fees" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_phase_fees" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_change_orders" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_change_orders" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_change_orders" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_change_orders" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_budget_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budget_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budget_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budget_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "project_phase_fees_tenant_idx" on "better_supabase"."project_phase_fees" ("tenant_id");
create index if not exists "project_budget_lines_tenant_idx" on "better_supabase"."project_budget_lines" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."project_budgets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."project_billing_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What project-budgets declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_project_budgets"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"project-budgets","level":6,"operations":{"read":"project_budgets.read","manage":"project_budgets.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_project_budgets"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_project_budgets"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block-data project-budgets
-- @bsb-hash sha256:9c5009c40951f3cf59a207824900c5b6570a4b022f838101bbd57a94859a555f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('project-budgets', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block project-budgets@1 managed
-- @bsb-hash sha256:74ea7c1fee72d2ae155632ac9a7ef535ad42f20158ccacfe134afa91eaf5e8f4
-- Hours and money budgets per project with lines per work item or person, actuals from time entries at the rate card's cost and from invoiced time, warn and stop thresholds, a profitability view with margin, unbilled work ageing and a billing preview.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Project budgets: hours and money per project with lines per work item or
-- person, actuals from time entries at the rate card's cost and from invoiced
-- time, warn and stop thresholds, a margin view, unbilled work ageing and a
-- billing preview. Nothing here posts on the ledger.

-- A project's budget: hours and money to spend, the share of each that warns
-- and the share that stops further time, and what to do on reaching them.
-- Money is minor units of the budget's currency (ADR 0037).
create table "better_supabase"."project_budgets" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "project_id" uuid not null unique references "better_supabase"."projects" ("id") on delete cascade,
  "name" text not null default 'Budget' constraint bsb_project_budgets_name_check check (length("name") >= 1 and length("name") <= 200),
  "currency" char(3) not null constraint bsb_project_budgets_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "hours_budget" numeric constraint bsb_project_budgets_hours_budget_check check ("hours_budget" is null or "hours_budget" >= 0),
  "amount_budget" bigint constraint bsb_project_budgets_amount_budget_check check ("amount_budget" is null or "amount_budget" >= 0),
  -- Shares of the budget in basis points: 8000 is 80%.
  "warn_bps" integer not null default 8000 constraint bsb_project_budgets_warn_bps_check check ("warn_bps" >= 1 and "warn_bps" <= 100000),
  "stop_bps" integer not null default 10000 constraint bsb_project_budgets_stop_bps_check check ("stop_bps" >= 1 and "stop_bps" <= 100000),
  "mode" text not null default 'warn' constraint bsb_project_budgets_mode_check check ("mode" in ('ignore', 'warn', 'stop')),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_budgets_check check ("warn_bps" <= "stop_bps")
);
create index "project_budgets_tenant_idx" on "better_supabase"."project_budgets" ("org_id", "created_at" desc);
alter table "better_supabase"."project_budgets" enable row level security;
revoke all on "better_supabase"."project_budgets" from public, anon, authenticated;
grant select on "better_supabase"."project_budgets" to authenticated;
grant all on "better_supabase"."project_budgets" to service_role;
create policy bsb_project_budgets_read on "better_supabase"."project_budgets"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A line of a budget: hours and money for one work item, or for one person
-- (a role). Lines are a breakdown the totals do not have to add up to.
create table "better_supabase"."project_budget_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_budget_lines_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_project_budget_lines_kind_check check ("kind" in ('task', 'role')),
  "label" text not null constraint bsb_project_budget_lines_label_check check (length("label") >= 1 and length("label") <= 200),
  "task_id" uuid,
  "user_id" uuid,
  "hours" numeric constraint bsb_project_budget_lines_hours_check check ("hours" is null or "hours" >= 0),
  "amount" bigint constraint bsb_project_budget_lines_amount_check check ("amount" is null or "amount" >= 0),
  unique ("budget_id", "position"),
  constraint bsb_project_budget_lines_check check (("kind" = 'task' and "task_id" is not null and "user_id" is null)
    or ("kind" = 'role' and "user_id" is not null and "task_id" is null))
);
alter table "better_supabase"."project_budget_lines" enable row level security;
revoke all on "better_supabase"."project_budget_lines" from public, anon, authenticated;
grant select on "better_supabase"."project_budget_lines" to authenticated;
grant all on "better_supabase"."project_budget_lines" to service_role;
create policy bsb_project_budget_lines_read on "better_supabase"."project_budget_lines"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- How a project is billed, next to its budget: one row per budget.
create table "better_supabase"."project_billing_methods" (
  "budget_id" uuid primary key references "better_supabase"."project_budgets" ("id") on delete cascade,
  "org_id" uuid not null,
  "method" text not null constraint bsb_project_billing_methods_method_check check ("method" in ('fixed_price', 'time_and_materials', 'hours_card', 'subscription', 'per_phase')),
  -- The prepaid card that pays for time under the hours_card method.
  "hours_card_id" uuid references "better_supabase"."hours_cards" ("id") on delete set null,
  -- The fee per period under the subscription method, in minor units.
  "fee" bigint constraint bsb_project_billing_methods_fee_check check ("fee" is null or "fee" >= 0),
  "interval" text constraint bsb_project_billing_methods_interval_check check ("interval" in ('monthly', 'quarterly', 'yearly')),
  "starts_on" date,
  "ends_on" date,
  "last_billed_period" date,
  "updated_at" timestamptz not null default now(),
  constraint bsb_project_billing_methods_check check ("method" <> 'subscription' or ("fee" is not null and "interval" is not null and "starts_on" is not null)),
  constraint bsb_project_billing_methods_check1 check ("method" <> 'hours_card' or "hours_card_id" is not null)
);
create index "project_billing_methods_tenant_idx" on "better_supabase"."project_billing_methods" ("org_id");
create index "project_billing_methods_card_idx" on "better_supabase"."project_billing_methods" ("hours_card_id");
alter table "better_supabase"."project_billing_methods" enable row level security;
revoke all on "better_supabase"."project_billing_methods" from public, anon, authenticated;
grant select on "better_supabase"."project_billing_methods" to authenticated;
grant all on "better_supabase"."project_billing_methods" to service_role;
create policy bsb_project_billing_methods_read on "better_supabase"."project_billing_methods"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- A phase of a project billed on its own, under the per_phase method.
create table "better_supabase"."project_phase_fees" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "position" integer not null constraint bsb_project_phase_fees_position_check check ("position" >= 0),
  "label" text not null constraint bsb_project_phase_fees_label_check check (length("label") >= 1 and length("label") <= 200),
  "amount" bigint not null constraint bsb_project_phase_fees_amount_check check ("amount" >= 0),
  "completed_at" timestamptz,
  "billed_at" timestamptz,
  unique ("budget_id", "position"),
  constraint bsb_project_phase_fees_check check ("billed_at" is null or "completed_at" is not null)
);
alter table "better_supabase"."project_phase_fees" enable row level security;
revoke all on "better_supabase"."project_phase_fees" from public, anon, authenticated;
grant select on "better_supabase"."project_phase_fees" to authenticated;
grant all on "better_supabase"."project_phase_fees" to service_role;
create policy bsb_project_phase_fees_read on "better_supabase"."project_phase_fees"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Extra work and reduced work (meer- en minderwerk) on a budget. A change is
-- a positive amount of hours and money in one direction; only an approved one
-- moves the budget.
create table "better_supabase"."project_change_orders" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "budget_id" uuid not null references "better_supabase"."project_budgets" ("id") on delete cascade,
  "number" integer not null constraint bsb_project_change_orders_number_check check ("number" > 0),
  "title" text not null constraint bsb_project_change_orders_title_check check (length("title") >= 1 and length("title") <= 200),
  "kind" text not null constraint bsb_project_change_orders_kind_check check ("kind" in ('addition', 'reduction')),
  "hours" numeric not null default 0 constraint bsb_project_change_orders_hours_check check ("hours" >= 0),
  "amount" bigint not null default 0 constraint bsb_project_change_orders_amount_check check ("amount" >= 0),
  "reason" text,
  "status" text not null default 'draft' constraint bsb_project_change_orders_status_check check ("status" in ('draft', 'submitted', 'approved', 'rejected', 'withdrawn')),
  "submitted_at" timestamptz,
  "decided_by" uuid,
  "decided_at" timestamptz,
  "decision_note" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("budget_id", "number"),
  constraint bsb_project_change_orders_check check ("hours" > 0 or "amount" > 0)
);
create index "project_change_orders_budget_idx" on "better_supabase"."project_change_orders" ("budget_id", "status");
create index "project_change_orders_tenant_idx" on "better_supabase"."project_change_orders" ("org_id");
alter table "better_supabase"."project_change_orders" enable row level security;
revoke all on "better_supabase"."project_change_orders" from public, anon, authenticated;
grant select on "better_supabase"."project_change_orders" to authenticated;
grant all on "better_supabase"."project_change_orders" to service_role;
create policy bsb_project_change_orders_read on "better_supabase"."project_change_orders"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))));

-- Saves a project's budget, replacing the one it had. budget: { name,
-- currency, hoursBudget, amountBudget (minor units, text), warnBps, stopBps,
-- mode (ignore, warn or stop) }. lines: when given, replaces the budget's
-- lines: [{ kind (task or role), label, taskId or userId, hours, amount }].

create or replace function "better_supabase"."save_project_budget"(tenant uuid, project_id uuid, budget jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_input jsonb := coalesce(save_project_budget.budget, '{}'::jsonb);
  v_project "better_supabase"."projects"%rowtype;
  v_row "better_supabase"."project_budgets"%rowtype;
  v_existed boolean;
  v_line jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_project_budget.tenant, 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select * into v_project from "better_supabase"."projects" x
    where x."id" = save_project_budget.project_id and x."org_id" = save_project_budget.tenant;
  if not found then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  if coalesce(v_input ->> 'currency', '') !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  if save_project_budget.lines is not null and jsonb_typeof(save_project_budget.lines) <> 'array' then
    raise exception 'lines must be a list' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end if;
  v_existed := exists (select 1 from "better_supabase"."project_budgets" x where x."project_id" = v_project."id");
  begin
    insert into "better_supabase"."project_budgets" ("org_id", "project_id", "name", "currency", "hours_budget", "amount_budget",
      "warn_bps", "stop_bps", "mode", "created_by")
    values (v_project."org_id", v_project."id", coalesce(nullif(trim(v_input ->> 'name'), ''), 'Budget'), v_input ->> 'currency',
      (v_input ->> 'hoursBudget')::numeric, (v_input ->> 'amountBudget')::bigint,
      coalesce((v_input ->> 'warnBps')::integer, 8000), coalesce((v_input ->> 'stopBps')::integer, 10000),
      coalesce(nullif(v_input ->> 'mode', ''), 'warn'), auth.uid())
    on conflict ("project_id") do update set
      "name" = excluded."name", "currency" = excluded."currency", "hours_budget" = excluded."hours_budget",
      "amount_budget" = excluded."amount_budget", "warn_bps" = excluded."warn_bps", "stop_bps" = excluded."stop_bps",
      "mode" = excluded."mode", "updated_at" = now()
    returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or check_violation then
      raise exception 'hours, amounts and thresholds are zero or more, warn is not above stop, and mode is ignore, warn or stop' using errcode = '22023', hint = 'PROJECT_BUDGET_INVALID';
  end;
  if save_project_budget.lines is not null then
    delete from "better_supabase"."project_budget_lines" x where x."budget_id" = v_row."id";
    for v_line in select value from jsonb_array_elements(save_project_budget.lines) loop
      begin
        if coalesce(v_line ->> 'kind', '') = 'task' and not exists (
          select 1 from "better_supabase"."tasks" y
          where y."id" = (v_line ->> 'taskId')::uuid and y."org_id" = v_row."org_id"
        ) then
          raise exception 'the work item is unknown or not in this organization' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
        end if;
        insert into "better_supabase"."project_budget_lines" ("org_id", "budget_id", "position", "kind", "label", "task_id", "user_id", "hours", "amount")
        values (v_row."org_id", v_row."id", v_position, v_line ->> 'kind', coalesce(nullif(trim(v_line ->> 'label'), ''), ''),
          (v_line ->> 'taskId')::uuid, (v_line ->> 'userId')::uuid, (v_line ->> 'hours')::numeric, (v_line ->> 'amount')::bigint);
      exception
        when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
          raise exception 'a line is a task with a taskId or a role with a userId, has a label, and its hours and amount are zero or more' using errcode = '22023', hint = 'PROJECT_BUDGET_LINE_INVALID';
      end;
      v_position := v_position + 1;
    end loop;
  end if;
  if v_existed then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_budget"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's budget with its lines.
create or replace function "better_supabase"."get_project_budget"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = get_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_budget"(uuid) to authenticated, service_role;

-- The budgets of an organization, newest first.
create or replace function "better_supabase"."list_project_budgets"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_project_budgets.tenant, 'project_budgets.read'), false)) then
    raise exception 'not allowed to read project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'projectId', x."project_id",
      'name', x."name", 'currency', x."currency", 'hoursBudget', x."hours_budget",
      'amountBudget', x."amount_budget"::text, 'warnBps', x."warn_bps", 'stopBps', x."stop_bps",
      'mode', x."mode", 'createdBy', x."created_by", 'createdAt', x."created_at",
      'updatedAt', x."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = x."id")) order by x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."project_budgets" x where x."org_id" = list_project_budgets.tenant
  );
end;
$$;
revoke execute on function "better_supabase"."list_project_budgets"(uuid) from public, anon;
grant execute on function "better_supabase"."list_project_budgets"(uuid) to authenticated, service_role;

-- Removes a project's budget and its lines. Returns the budget it removed.
create or replace function "better_supabase"."delete_project_budget"(project_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."project_budgets"%rowtype;
  v_result jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_budgets" x where x."project_id" = delete_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  v_result := jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'projectId', v_row."project_id",
      'name', v_row."name", 'currency', v_row."currency", 'hoursBudget', v_row."hours_budget",
      'amountBudget', v_row."amount_budget"::text, 'warnBps', v_row."warn_bps", 'stopBps', v_row."stop_bps",
      'mode', v_row."mode", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at",
      'updatedAt', v_row."updated_at",
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'label', y."label",
        'taskId', y."task_id", 'userId', y."user_id", 'hours', y."hours", 'amount', y."amount"::text) order by y."position"), '[]'::jsonb)
        from "better_supabase"."project_budget_lines" y where y."budget_id" = v_row."id"));
  delete from "better_supabase"."project_budgets" x where x."id" = v_row."id";
  null;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."delete_project_budget"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_project_budget"(uuid) to authenticated, service_role;

-- What a project has used against its budget, for the functions below, which
-- check access first. Hours count all finished time on the project and its
-- work items. Cost is the time at the rate card's cost in the budget's
-- currency; the time of another currency is counted in otherCurrencyHours.
-- extra_hours and extra_amount are work still to be logged.
create or replace function "better_supabase"."project_budget_figures"(project_id uuid, extra_hours numeric, extra_amount bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_budget "better_supabase"."project_budgets"%rowtype;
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
  select * into v_project from "better_supabase"."projects" x where x."id" = project_budget_figures.project_id;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = project_budget_figures.project_id;
  v_has := found;
  with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."org_id" = v_project."org_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
    'otherCurrencyHours', (select round(coalesce(sum(s.seconds) filter (where v_has and s.cost is not null and s.cost_currency <> v_budget."currency"), 0) / 3600.0, 2) from spent s),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billed', t.billed::text,
        'unbilled', t.unbilled::text, 'margin', (t.billed - t.cost)::text, 'forecastMargin', (t.billed + t.unbilled - t.cost)::text) order by t.currency), '[]'::jsonb)
      from (select m.currency, sum(m.cost)::bigint as cost, sum(m.billed)::bigint as billed, sum(m.unbilled)::bigint as unbilled
        from money m group by m.currency) t))
  into v_actual;
  v_hours := (v_actual ->> 'hours')::numeric;
  if v_has then
    v_cost := coalesce((select (t ->> 'cost')::bigint from jsonb_array_elements(v_actual -> 'totals') t where t ->> 'currency' = v_budget."currency"), 0);
    if coalesce(v_budget."hours_budget", 0) > 0 then
      v_hours_bps := round((v_hours + coalesce(project_budget_figures.extra_hours, 0)) * 10000 / v_budget."hours_budget");
    end if;
    if coalesce(v_budget."amount_budget", 0) > 0 then
      v_amount_bps := round((v_cost + coalesce(project_budget_figures.extra_amount, 0)) * 10000.0 / v_budget."amount_budget");
    end if;
    v_used := greatest(coalesce(v_hours_bps, 0), coalesce(v_amount_bps, 0));
    if v_used >= v_budget."stop_bps" then
      v_status := 'stop';
    elsif v_used >= v_budget."warn_bps" then
      v_status := 'warn';
    end if;
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."org_id" = v_project."org_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  )
    select coalesce(jsonb_agg(jsonb_build_object('id', ln."id", 'kind', ln."kind", 'label', ln."label",
        'taskId', ln."task_id", 'userId', ln."user_id", 'hoursBudget', ln."hours", 'amountBudget', ln."amount"::text,
        'hours', round(coalesce(a.seconds, 0) / 3600.0, 2), 'cost', coalesce(a.cost, 0)::text) order by ln."position"), '[]'::jsonb)
    into v_lines
    from "better_supabase"."project_budget_lines" ln
    left join lateral (
      select sum(s.seconds) as seconds,
        sum(round(s.seconds / 3600.0 * s.cost)) filter (where s.cost is not null and s.cost_currency = v_budget."currency") as cost
      from spent s
      where (ln."kind" = 'task' and s.subject_type = 'task' and s.subject_id = ln."task_id"::text)
        or (ln."kind" = 'role' and s.user_id = ln."user_id")
    ) a on true
    where ln."budget_id" = v_budget."id";
  end if;
  return jsonb_build_object(
    'projectId', v_project."id",
    'organizationId', v_project."org_id",
    'hours', v_actual -> 'hours',
    'uncostedHours', v_actual -> 'uncostedHours',
    'unratedHours', v_actual -> 'unratedHours',
    'otherCurrencyHours', v_actual -> 'otherCurrencyHours',
    'totals', v_actual -> 'totals',
    'budget', case when v_has then jsonb_build_object(
      'id', v_budget."id", 'name', v_budget."name", 'currency', v_budget."currency",
      'hoursBudget', v_budget."hours_budget", 'amountBudget', v_budget."amount_budget"::text,
      'warnBps', v_budget."warn_bps", 'stopBps', v_budget."stop_bps", 'mode', v_budget."mode") end,
    'hoursUsedBps', v_hours_bps,
    'amountUsedBps', v_amount_bps,
    'costUsed', case when v_has then v_cost::text end,
    'status', case when v_has then v_status else 'none' end,
    'lines', v_lines);
end;
$$;
revoke execute on function "better_supabase"."project_budget_figures"(uuid, numeric, bigint) from public, anon, authenticated;

-- A project's profitability: hours and cost against the budget, per line,
-- with the margin per currency. Margin is the time billed on invoices less
-- its cost; forecastMargin adds the billable time not yet billed at its rate.
create or replace function "better_supabase"."project_profitability"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_profitability.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."org_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return "better_supabase"."project_budget_figures"(v_project."id", 0, 0);
end;
$$;
revoke execute on function "better_supabase"."project_profitability"(uuid) from public, anon;
grant execute on function "better_supabase"."project_profitability"(uuid) to authenticated, service_role;

-- Whether logging more time stays inside the budget. Returns the figures with
-- extra_hours and extra_amount added. A project in stop mode that the work
-- would take to its stop threshold raises a conflict instead.
create or replace function "better_supabase"."check_project_budget"(project_id uuid, extra_hours numeric default 0, extra_amount bigint default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_result jsonb;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = check_project_budget.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."org_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  v_result := "better_supabase"."project_budget_figures"(v_project."id", check_project_budget.extra_hours, check_project_budget.extra_amount);
  if v_result #>> '{budget,mode}' = 'stop' and v_result ->> 'status' = 'stop' then
    raise exception 'the project budget is used up' using errcode = 'PT409', hint = 'PROJECT_BUDGET_STOPPED';
  end if;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."check_project_budget"(uuid, numeric, bigint) to authenticated, service_role;

-- The billable time no invoice has billed, by how long ago it was worked on
-- as_of (today by default), valued at its rate: 0 to 30, 31 to 60, 61 to 90
-- and more than 90 days.
create or replace function "better_supabase"."project_unbilled_ageing"(project_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_as_of date := coalesce(project_unbilled_ageing.as_of, current_date);
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_unbilled_ageing.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."org_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."org_id" = v_project."org_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
    open as (
      select s.seconds, s.rate, s.rate_currency,
        case when v_as_of - s.started_on <= 30 then '0-30' when v_as_of - s.started_on <= 60 then '31-60'
          when v_as_of - s.started_on <= 90 then '61-90' else '90+' end as bucket
      from spent s where s.billable and not s.is_billed and s.started_on <= v_as_of
    )
    select jsonb_build_object(
      'projectId', v_project."id", 'asOf', v_as_of,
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
revoke execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) from public, anon;
grant execute on function "better_supabase"."project_unbilled_ageing"(uuid, date) to authenticated, service_role;

-- What billing the project now would charge: the unbilled billable time per
-- person and rate, with the totals per currency. The preview saves nothing.
create or replace function "better_supabase"."project_billing_preview"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_billing_preview.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."org_id", 'project_budgets.read'), false)) then
    raise exception 'no such project you can read' using errcode = 'P0002', hint = 'PROJECT_BUDGET_PROJECT_NOT_FOUND';
  end if;
  return (
    with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds,
      x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      (x."started_at" at time zone 'UTC')::date as started_on, x."billable" as billable,
      card.cost, card.currency as cost_currency,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency,
      (d."entry_id" is not null) as is_billed,
      d."seconds" as billed_seconds, d."rate" as billed_rate, d."currency"::text as billed_currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
    where x."org_id" = v_project."org_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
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
      'projectId', v_project."id",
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
revoke execute on function "better_supabase"."project_billing_preview"(uuid) from public, anon;
grant execute on function "better_supabase"."project_billing_preview"(uuid) to authenticated, service_role;

-- Sets how a project is billed: attrs is { method (fixed_price,
-- time_and_materials, hours_card, subscription or per_phase), hoursCardId, fee
-- (minor units), interval (monthly, quarterly or yearly), startsOn, endsOn }.
-- phases, for per_phase, replaces the phase fees: [{ label, amount }]. Needs
-- project_budgets.manage.
create or replace function "better_supabase"."save_project_billing_method"(tenant uuid, project_id uuid, attrs jsonb, phases jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(save_project_billing_method.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
  v_phase jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = save_project_billing_method.project_id and x."org_id" = save_project_billing_method.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."org_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."org_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  if save_project_billing_method.phases is not null and jsonb_typeof(save_project_billing_method.phases) <> 'array' then
    raise exception 'phases must be a list' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end if;
  begin
    insert into "better_supabase"."project_billing_methods" ("budget_id", "org_id", "method", "hours_card_id", "fee", "interval", "starts_on", "ends_on")
    values (v_budget."id", v_budget."org_id", v_a ->> 'method', (v_a ->> 'hoursCardId')::uuid, (v_a ->> 'fee')::bigint, v_a ->> 'interval', (v_a ->> 'startsOn')::date, (v_a ->> 'endsOn')::date)
    on conflict ("budget_id") do update set "method" = excluded."method", "hours_card_id" = excluded."hours_card_id", "fee" = excluded."fee",
      "interval" = excluded."interval", "starts_on" = excluded."starts_on", "ends_on" = excluded."ends_on", "updated_at" = now()
    returning * into v_row;
    if save_project_billing_method.phases is not null then
      if exists (select 1 from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id" and y."billed_at" is not null) then
        raise exception 'a billed phase cannot be replaced' using errcode = 'PT409', hint = 'PROJECT_PHASE_BILLED';
      end if;
      delete from "better_supabase"."project_phase_fees" y where y."budget_id" = v_budget."id";
      for v_phase in select value from jsonb_array_elements(save_project_billing_method.phases) loop
        insert into "better_supabase"."project_phase_fees" ("org_id", "budget_id", "position", "label", "amount")
        values (v_budget."org_id", v_budget."id", v_position, coalesce(v_phase ->> 'label', ''), (v_phase ->> 'amount')::bigint);
        v_position := v_position + 1;
      end loop;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or foreign_key_violation then
    raise exception 'the method is incomplete: subscription needs a fee, interval and start, hours_card needs a known card, and phases need a label and an amount' using errcode = '22023', hint = 'PROJECT_BILLING_INVALID';
  end;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."org_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."save_project_billing_method"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- A project's billing method with its phase fees, or null when none is set.
create or replace function "better_supabase"."get_project_billing_method"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_billing_methods"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = get_project_billing_method.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."org_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."project_billing_methods" x where x."budget_id" = v_budget."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('budgetId', v_row."budget_id", 'projectId', v_budget."project_id", 'organizationId', v_row."org_id", 'method', v_row."method", 'hoursCardId', v_row."hours_card_id", 'fee', v_row."fee"::text, 'interval', v_row."interval", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'lastBilledPeriod', v_row."last_billed_period", 'updatedAt', v_row."updated_at",
      'phases', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'label', y."label", 'amount', y."amount"::text, 'completedAt', y."completed_at", 'billedAt', y."billed_at") order by y."position"), '[]'::jsonb) from "better_supabase"."project_phase_fees" y where y."budget_id" = v_row."budget_id"));
end;
$$;
revoke execute on function "better_supabase"."get_project_billing_method"(uuid) from public, anon;
grant execute on function "better_supabase"."get_project_billing_method"(uuid) to authenticated, service_role;

-- Marks a phase complete or billed: attrs is { complete, billed } as booleans.
-- Needs project_budgets.manage.
create or replace function "better_supabase"."update_project_phase"(phase_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a jsonb := coalesce(update_project_phase.attrs, '{}'::jsonb);
  v_row "better_supabase"."project_phase_fees"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_phase_fees" x where x."id" = update_project_phase.phase_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'project_budgets.read'), false)) then
    raise exception 'no such phase you can read' using errcode = 'P0002', hint = 'PROJECT_PHASE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  begin
    update "better_supabase"."project_phase_fees" x set
      "completed_at" = case when v_a ? 'complete' then (case when (v_a ->> 'complete')::boolean then coalesce(x."completed_at", now()) end) else x."completed_at" end,
      "billed_at" = case when v_a ? 'billed' then (case when (v_a ->> 'billed')::boolean then coalesce(x."billed_at", now()) end) else x."billed_at" end
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or invalid_text_representation then
    raise exception 'a phase must be complete before it is billed' using errcode = '22023', hint = 'PROJECT_PHASE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'budgetId', v_row."budget_id", 'label', v_row."label", 'amount', v_row."amount"::text, 'completedAt', v_row."completed_at", 'billedAt', v_row."billed_at");
end;
$$;
revoke execute on function "better_supabase"."update_project_phase"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_project_phase"(uuid, jsonb) to authenticated, service_role;

-- Starts a change order on a project's budget: attrs is { title, kind
-- (addition or reduction), hours, amount (minor units), reason }. It is a draft
-- until submitted. Needs project_budgets.manage.
create or replace function "better_supabase"."create_change_order"(tenant uuid, project_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_change_order.attrs, '{}'::jsonb);
  v_budget "better_supabase"."project_budgets"%rowtype;
  v_row "better_supabase"."project_change_orders"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = create_change_order.project_id and x."org_id" = create_change_order.tenant;
  if not found then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."org_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."org_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('change_order:' || v_budget."id"::text, 0));
  begin
    insert into "better_supabase"."project_change_orders" ("org_id", "budget_id", "number", "title", "kind", "hours", "amount", "reason", "created_by")
    values (v_budget."org_id", v_budget."id",
      coalesce((select max(y."number") from "better_supabase"."project_change_orders" y where y."budget_id" = v_budget."id"), 0) + 1,
      coalesce(v_a ->> 'title', ''), v_a ->> 'kind', coalesce((v_a ->> 'hours')::numeric, 0), coalesce((v_a ->> 'amount')::bigint, 0), v_a ->> 'reason', auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a change order has a title, a kind of addition or reduction and hours or an amount above zero' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
  end;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_change_order"(uuid, uuid, jsonb) to authenticated, service_role;

-- Moves a change order along: action is submit (draft to submitted), withdraw
-- (a draft or submitted one), approve or reject (a submitted one). An approved
-- change moves the budget; a decided one is final. Needs project_budgets.manage.
create or replace function "better_supabase"."decide_change_order"(change_id uuid, action text, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."project_change_orders"%rowtype;
  v_to text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."project_change_orders" x where x."id" = decide_change_order.change_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'project_budgets.read'), false)) then
    raise exception 'no such change order you can read' using errcode = 'P0002', hint = 'BUDGET_CHANGE_ORDER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'project_budgets.manage'), false)) then
    raise exception 'not allowed to manage project budgets' using errcode = '42501', hint = 'PROJECT_BUDGET_FORBIDDEN';
  end if;
  select k.t into v_to from (values
    ('submit', 'draft', 'submitted'), ('approve', 'submitted', 'approved'), ('reject', 'submitted', 'rejected'),
    ('withdraw', 'draft', 'withdrawn'), ('withdraw', 'submitted', 'withdrawn')) as k(a, f, t)
  where k.a = decide_change_order.action and k.f = v_row."status";
  if v_to is null then
    if decide_change_order.action not in ('submit', 'approve', 'reject', 'withdraw') then
      raise exception 'action is submit, approve, reject or withdraw' using errcode = '22023', hint = 'BUDGET_CHANGE_ORDER_INVALID';
    end if;
    raise exception 'the change order is not in a state that action applies to' using errcode = 'PT409', hint = 'BUDGET_CHANGE_ORDER_STATE';
  end if;
  update "better_supabase"."project_change_orders" x set "status" = v_to,
    "submitted_at" = case when v_to = 'submitted' then now() else x."submitted_at" end,
    "decided_by" = case when v_to in ('approved', 'rejected') then auth.uid() else x."decided_by" end,
    "decided_at" = case when v_to in ('approved', 'rejected') then now() else x."decided_at" end,
    "decision_note" = case when v_to in ('approved', 'rejected') then decide_change_order.note else x."decision_note" end
  where x."id" = v_row."id" returning * into v_row;
  if v_to = 'submitted' then
    null;
  elsif v_to = 'approved' then
    null;
  elsif v_to = 'rejected' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'budgetId', v_row."budget_id", 'number', v_row."number", 'title', v_row."title", 'kind', v_row."kind", 'hours', v_row."hours"::text, 'amount', v_row."amount"::text, 'reason', v_row."reason", 'status', v_row."status", 'submittedAt', v_row."submitted_at", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'decisionNote', v_row."decision_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."decide_change_order"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."decide_change_order"(uuid, text, text) to authenticated, service_role;

-- The change orders of a project's budget, oldest first. status narrows them.
create or replace function "better_supabase"."list_change_orders"(project_id uuid, status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_budget "better_supabase"."project_budgets"%rowtype;
begin
  select * into v_budget from "better_supabase"."project_budgets" x where x."project_id" = list_change_orders.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_budget."org_id", 'project_budgets.read'), false)) then
    raise exception 'the project has no budget' using errcode = 'P0002', hint = 'PROJECT_BUDGET_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."org_id", 'budgetId', q."budget_id", 'number', q."number", 'title', q."title", 'kind', q."kind", 'hours', q."hours"::text, 'amount', q."amount"::text, 'reason', q."reason", 'status', q."status", 'submittedAt', q."submitted_at", 'decidedBy', q."decided_by", 'decidedAt', q."decided_at", 'decisionNote', q."decision_note", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."number"), '[]'::jsonb)
    from "better_supabase"."project_change_orders" q
    where q."budget_id" = v_budget."id" and (list_change_orders.status is null or q."status" = list_change_orders.status)
  );
end;
$$;
revoke execute on function "better_supabase"."list_change_orders"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_change_orders"(uuid, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."project_budgets" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budgets" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budgets" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budgets" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_billing_methods" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_billing_methods" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_billing_methods" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_billing_methods" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_phase_fees" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_phase_fees" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_phase_fees" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_phase_fees" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_change_orders" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_change_orders" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_change_orders" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_change_orders" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."project_budget_lines" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('project_budgets.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."project_budget_lines" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."project_budget_lines" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."project_budget_lines" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "project_phase_fees_tenant_idx" on "better_supabase"."project_phase_fees" ("org_id");
create index "project_budget_lines_tenant_idx" on "better_supabase"."project_budget_lines" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."project_budgets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."project_billing_methods"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What project-budgets declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_project_budgets"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"project-budgets","level":6,"operations":{"read":"project_budgets.read","manage":"project_budgets.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_project_budgets"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_project_budgets"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_206_project_budgets.sql
-- better-supabase module: project-budgets
-- @bsb-block-data project-budgets
-- @bsb-hash sha256:9c5009c40951f3cf59a207824900c5b6570a4b022f838101bbd57a94859a555f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('project-budgets', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
