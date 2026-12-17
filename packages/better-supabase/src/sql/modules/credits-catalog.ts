import type { BlockSqlContext } from "../context.ts";

import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { sqlString } from "../../core/template.ts";
import { whenAbsent } from "../record-guard.ts";
import { fail, userGrant } from "../shared.ts";
import { decimalsOf } from "./credits-functions.ts";
import { moduleOperations } from "./permissions-model.ts";

/**
 * The rate card and the plan allowances: what a unit of each meter costs, and
 * the credits each plan grants per period. Platform-wide, so only the service
 * role or platform staff with `credits.grant` change them.
 */
export function creditsCatalogFunctions(ctx: BlockSqlContext): string {
  const rates = ctx.table("rates");
  const allowances = ctx.table("allowances");
  const r = (column: string): string => ctx.col("rates", column);
  const w = (column: string): string => ctx.col("allowances", column);
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const ops = moduleOperations("credits");
  const staff = ctx.staff(ctx.permission("grant", ops.grant));
  const usage = ctx.of("usage");

  const forbidden = (message: string): string =>
    fail("CREDITS_FORBIDDEN", message);

  const invalid = (message: string): string =>
    fail("CREDITS_INVALID", message, "22023");

  const stale = (message: string): string =>
    fail(STALE_WRITE, message, STALE_WRITE_SQLSTATE);

  const rateJson = (row: string): string =>
    `jsonb_build_object('meter', ${row}.${r("meter")}, 'credits', ${row}.${r("credits")}::text, 'per', ${row}.${r("per")}::text,
      'unit', coalesce(${row}.${r("unit")}, ${usage.fn("usage_meters")}() -> ${row}.${r("meter")} ->> 'unit'),
      'label', coalesce(${row}.${r("label")}, ${usage.fn("usage_meters")}() -> ${row}.${r("meter")} ->> 'label'), 'updatedAt', ${row}.${r("updatedAt")})`;

  const allowanceJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${w("id")}, 'organizationId', ${row}.${w("tenant")}, 'plan', ${row}.${w("plan")}, 'amount', ${row}.${w("amount")}::text,
      'period', ${row}.${w("period")}, 'createdAt', ${row}.${w("createdAt")}, 'updatedAt', ${row}.${w("updatedAt")})`;

  const rateRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('meter', ${row}.${r("meter")}, 'credits', ${row}.${r("credits")}::text, 'per', ${row}.${r("per")}::text, 'unit', ${row}.${r("unit")})`,
      subject: `'credit-rates/' || ${row}.${r("meter")}`,
      audit: {
        category: "configuration",
        targetType: "credit_rate",
        recordId: `${row}.${r("meter")}`,
        summary: sqlString(summary),
      },
    });

  const allowanceRecord = (
    type: string,
    row: string,
    summary: string,
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${w("tenant")}, 'plan', ${row}.${w("plan")}, 'amount', ${row}.${w("amount")}::text, 'period', ${row}.${w("period")})`,
      subject: `'credit-allowances/' || ${row}.${w("id")}::text`,
      tenant: `${row}.${w("tenant")}`,
      audit: {
        category: "configuration",
        targetType: "credit_allowance",
        recordId: `${row}.${w("id")}::text`,
        summary: sqlString(summary),
      },
    });

  return `
-- Sets what one use of meter costs: credits per "per" units (default 1),
-- with an optional unit and label for price lists. A meter outside the
-- usage meter catalog is refused when the catalog lists any. expected_version
-- is the rate's updatedAt as the caller read it: a rate changed since is
-- refused with STALE_WRITE. Service role or platform staff with credits.grant.
create or replace function ${fn("set_credit_rate")}(meter text, credits numeric, per numeric default 1, unit text default null, label text default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate ${rates}%rowtype;
  v_new boolean;
  v_seen timestamptz;
begin
  if not ${staff} then
    ${forbidden("only the service role or platform staff set credit rates")}
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    ${invalid("credits must be zero or more and per above zero")}
  end if;
  if ${usage.fn("usage_meters")}() <> '{}'::jsonb and not (${usage.fn("usage_meters")}() ? set_credit_rate.meter) then
    ${fail("CREDITS_METER_UNKNOWN", "the meter is not in the usage meter catalog", "22023")}
  end if;
  select x.${r("updatedAt")} into v_seen from ${rates} x where x.${r("meter")} = set_credit_rate.meter for update;
  v_new := not found;
  if set_credit_rate.expected_version is not null and not v_new and v_seen is distinct from set_credit_rate.expected_version then
    ${stale("the credit rate changed since it was read")}
  end if;
  insert into ${rates} as x (${r("meter")}, ${r("credits")}, ${r("per")}, ${r("unit")}, ${r("label")})
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict (${r("meter")}) do update set ${r("credits")} = excluded.${r("credits")}, ${r("per")} = excluded.${r("per")},
    ${r("unit")} = excluded.${r("unit")}, ${r("label")} = excluded.${r("label")}, ${r("updatedAt")} = now()
  returning * into v_rate;
  if v_new then
    ${rateRecord("credit_rate.created", "v_rate", "set a credit rate")}
  else
    ${rateRecord("credit_rate.updated", "v_rate", "changed a credit rate")}
  end if;
  return ${rateJson("v_rate")};
exception
  when check_violation then
    ${invalid("a meter is lowercase letters, digits and . _ : -, and a unit or label is short text")}
end;
$$;
${userGrant(`${fn("set_credit_rate")}(text, numeric, numeric, text, text, timestamptz)`)}

-- Removes meter from the rate card: its usage costs nothing from then on.
-- Service role or platform staff with credits.grant.
create or replace function ${fn("delete_credit_rate")}(meter text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate ${rates}%rowtype;
begin
  if not ${staff} then
    ${forbidden("only the service role or platform staff remove credit rates")}
  end if;
  delete from ${rates} x where x.${r("meter")} = delete_credit_rate.meter returning * into v_rate;
  if v_rate.${r("meter")} is null then
    return false;
  end if;
  ${rateRecord("credit_rate.deleted", "v_rate", "removed a credit rate")}
  return true;
end;
$$;
${userGrant(`${fn("delete_credit_rate")}(text)`)}

-- The rate card, by meter, with each meter's unit and label. Every signed-in
-- user may read it.
create or replace function ${fn("list_credit_rates")}()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(${rateJson("x")} order by x.${r("meter")}), '[]'::jsonb) from ${rates} x
$$;
${userGrant(`${fn("list_credit_rates")}()`)}

-- Sets the credits plan grants each period (day, week, month, year or
-- billing, the subscription's period), or with tenant set, that tenant's own
-- allowance (plan names it). A change applies from the next period.
-- expected_version is the allowance's updatedAt as the caller read it: one
-- changed since is refused with STALE_WRITE. Service role or platform staff
-- with credits.grant.
create or replace function ${fn("set_credit_allowance")}(tenant ${id}, plan text, amount numeric, period text default 'billing', expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${allowances}%rowtype;
  v_new boolean;
begin
  if not ${staff} then
    ${forbidden("only the service role or platform staff set credit allowances")}
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    ${invalid("an allowance needs an amount above zero and a period of day, week, month, year or billing")}
  end if;
  select * into v_row from ${allowances} x
    where (x.${w("tenant")} = set_credit_allowance.tenant or (x.${w("tenant")} is null and set_credit_allowance.tenant is null))
      and x.${w("plan")} = set_credit_allowance.plan
    for update;
  v_new := not found;
  if set_credit_allowance.expected_version is not null and not v_new
    and v_row.${w("updatedAt")} is distinct from set_credit_allowance.expected_version then
    ${stale("the credit allowance changed since it was read")}
  end if;
  if v_new then
    insert into ${allowances} (${w("tenant")}, ${w("plan")}, ${w("amount")}, ${w("period")})
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    ${allowanceRecord("credit_allowance.created", "v_row", "set a credit allowance")}
  else
    update ${allowances} x set ${w("amount")} = set_credit_allowance.amount, ${w("period")} = coalesce(set_credit_allowance.period, 'billing'),
      ${w("updatedAt")} = now()
      where x.${w("id")} = v_row.${w("id")}
      returning * into v_row;
    ${allowanceRecord("credit_allowance.updated", "v_row", "changed a credit allowance")}
  end if;
  return ${allowanceJson("v_row")};
exception
  when check_violation then
    ${invalid("a plan is 1 to 100 characters")}
end;
$$;
${userGrant(`${fn("set_credit_allowance")}(${id}, text, numeric, text, timestamptz)`)}

-- Removes an allowance; grants already made stay until they expire. Service
-- role or platform staff with credits.grant.
create or replace function ${fn("delete_credit_allowance")}(tenant ${id}, plan text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${allowances}%rowtype;
begin
  if not ${staff} then
    ${forbidden("only the service role or platform staff remove credit allowances")}
  end if;
  delete from ${allowances} x
    where (x.${w("tenant")} = delete_credit_allowance.tenant or (x.${w("tenant")} is null and delete_credit_allowance.tenant is null))
      and x.${w("plan")} = delete_credit_allowance.plan
    returning * into v_row;
  if v_row.${w("id")} is null then
    return false;
  end if;
  ${allowanceRecord("credit_allowance.deleted", "v_row", "removed a credit allowance")}
  return true;
end;
$$;
${userGrant(`${fn("delete_credit_allowance")}(${id}, text)`)}

-- The allowances: every plan's and every tenant's, or with tenant set, the
-- plans' and that tenant's own. Service role or platform staff with
-- credits.grant.
create or replace function ${fn("list_credit_allowances")}(tenant ${id} default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${staff} then
    ${forbidden("only the service role or platform staff read credit allowances")}
  end if;
  return coalesce((
    select jsonb_agg(${allowanceJson("x")} order by x.${w("tenant")} nulls first, x.${w("plan")})
    from ${allowances} x
    where list_credit_allowances.tenant is null or x.${w("tenant")} is null or x.${w("tenant")} = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_credit_allowances")}(${id})`)}
`;
}

/**
 * The trigger that pays for usage: every increase of a usage counter on a meter
 * with a rate debits the credits it costs, whichever function recorded it
 * (`record_usage`, `consume_quota`, `record_usage_batch`, a block's metering).
 */
export function usageTrigger(ctx: BlockSqlContext): string {
  const usage = ctx.of("usage");
  const counters = usage.table("counters");
  const c = (column: string): string => usage.col("counters", column);
  const rates = ctx.table("rates");
  const r = (column: string): string => ctx.col("rates", column);
  const fn = (name: string): string => ctx.fn(name);
  const scale = 10 ** decimalsOf(ctx);
  const enforce = ctx.flag("enforce", true);
  const trigger = ctx.trigger("credit_usage_consume");

  return `
-- Pays for usage in credits: an increase of a usage counter on a meter with
-- a rate debits what it costs, rounded up, from the tenant's grants.
create or replace function ${fn("credit_usage_consume")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delta numeric;
  v_rate ${rates}%rowtype;
  v_cost numeric;
begin
  v_delta := new.${c("value")} - case when tg_op = 'UPDATE' then old.${c("value")} else 0 end;
  if v_delta <= 0 then
    return null;
  end if;
  ${whenAbsent(`select * into v_rate from ${rates} x where x.${r("meter")} = new.${c("meter")};`, "return null;")}
  v_cost := round(ceil(v_delta * v_rate.${r("credits")} / v_rate.${r("per")} * ${String(scale)}) / ${String(scale)}, ${String(decimalsOf(ctx))});
  if v_cost <= 0 then
    return null;
  end if;
  perform ${fn("credit_lock")}(new.${c("tenant")});
  perform ${fn("credit_sync")}(new.${c("tenant")});
  perform ${fn("credit_debit")}(new.${c("tenant")}, v_cost, new.${c("meter")}, v_delta, 'consume', null, null, ${enforce ? "true" : "false"});
  return null;
end;
$$;
revoke execute on function ${fn("credit_usage_consume")}() from public, anon, authenticated;
-- No column list: a trigger on a column blocks the usage block from changing that column's type.
-- The function returns early when the value did not grow.
drop trigger if exists ${trigger} on ${counters};
create trigger ${trigger} after insert or update on ${counters}
  for each row execute function ${fn("credit_usage_consume")}();
`;
}
