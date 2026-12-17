import type { BlockSqlContext } from "../context.ts";

import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { sqlString } from "../../core/template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  extraFieldsArg,
  extraFieldsJson,
  fail,
  NOTHING,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The keys the grant reads return next to the extra columns. */
export const GRANT_RESERVED = ["fields", "organizationId"] as const;

/** Decimal places credits keep: the option, kept between 0 and 6. */
export function decimalsOf(ctx: BlockSqlContext): number {
  const decimals = Math.trunc(ctx.number("decimals", 2));

  return Math.min(6, Math.max(0, decimals));
}

/** The credits module's functions. */
export function creditsFunctions(ctx: BlockSqlContext): string {
  const accounts = ctx.table("accounts");
  const grants = ctx.table("grants");
  const transactions = ctx.table("transactions");
  const rates = ctx.table("rates");
  const allowances = ctx.table("allowances");
  const a = (column: string): string => ctx.col("accounts", column);
  const g = (column: string): string => ctx.col("grants", column);
  const t = (column: string): string => ctx.col("transactions", column);
  const r = (column: string): string => ctx.col("rates", column);
  const w = (column: string): string => ctx.col("allowances", column);
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const ops = moduleOperations("credits");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const grantKey = ctx.permission("grant", ops.grant);
  const staff = ctx.staff(grantKey);
  const usage = ctx.of("usage");
  const usageOps = moduleOperations("usage");
  const usageRecord = usage.permission("record", usageOps.record);
  const scale = 10 ** decimalsOf(ctx);
  const enforce = ctx.flag("enforce", true);
  const lowBalance = ctx.number("lowBalance", 0);
  const extras = ctx.extraColumns("grants", GRANT_RESERVED);
  const extra = extraFieldsArg(extras);
  const entitled = ctx.entitlements("tenant");
  const ledger = ctx.installed("ledger") ? ctx.of("ledger") : undefined;

  /** Rounds a numeric expression up to the configured precision. */
  const up = (value: string): string =>
    `round(ceil((${value}) * ${String(scale)}) / ${String(scale)}, ${String(decimalsOf(ctx))})`;

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("CREDITS_FORBIDDEN", message);

  const invalid = (message: string): string =>
    fail("CREDITS_INVALID", message, "22023");

  const hook = (
    name: string,
    ...args: readonly (readonly [string, string])[]
  ): string => ctx.hook(name, args);

  /** The credits a tenant can spend now: active grants that have not expired. */
  const available = (tenant: string): string =>
    `(select coalesce(sum(b.${g("remaining")}), 0) from ${grants} b where b.${g("tenant")} = ${tenant} and b.${g("status")} = 'active' and (b.${g("expiresAt")} is null or b.${g("expiresAt")} > now()))`;

  const threshold = (row: string): string =>
    `coalesce(${row}.${a("threshold")}, ${String(lowBalance)})`;

  const grantJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${g("id")}, 'organizationId', ${row}.${g("tenant")}, 'kind', ${row}.${g("kind")}, 'amount', ${row}.${g("amount")}::text,
      'remaining', ${row}.${g("remaining")}::text, 'expiresAt', ${row}.${g("expiresAt")}, 'periodStart', ${row}.${g("periodStart")}, 'status', ${row}.${g("status")},
      'reason', ${row}.${g("reason")}, 'referenceType', ${row}.${g("referenceType")}, 'referenceId', ${row}.${g("referenceId")}, 'createdBy', ${row}.${g("createdBy")},
      'createdAt', ${row}.${g("createdAt")}${extraFieldsJson(row, extras)})`;

  const transactionJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${t("id")}, 'organizationId', ${row}.${t("tenant")}, 'kind', ${row}.${t("kind")}, 'amount', ${row}.${t("amount")}::text,
      'uncovered', ${row}.${t("uncovered")}::text, 'grantId', ${row}.${t("grant")}, 'meter', ${row}.${t("meter")}, 'quantity', ${row}.${t("quantity")}::text,
      'slices', ${row}.${t("slices")}, 'balanceAfter', ${row}.${t("balanceAfter")}::text, 'reason', ${row}.${t("reason")}, 'actorId', ${row}.${t("actor")},
      'createdAt', ${row}.${t("createdAt")})`;

  const grantRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${g("tenant")}, 'id', ${row}.${g("id")}, 'kind', ${row}.${g("kind")}, 'amount', ${row}.${g("amount")}::text,
        'remaining', ${row}.${g("remaining")}::text, 'expiresAt', ${row}.${g("expiresAt")}, 'status', ${row}.${g("status")}, 'reason', ${row}.${g("reason")})`,
      subject: `'credit-grants/' || ${row}.${g("id")}::text`,
      tenant: `${row}.${g("tenant")}`,
      audit: {
        category: "billing",
        targetType: "credit_grant",
        recordId: `${row}.${g("id")}::text`,
        summary: sqlString(summary),
      },
    });

  const accountRecord = (type: string, tenant: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${tenant}, 'balance', ${available(tenant)}::text, 'threshold', ${row}.${a("threshold")}::text)`,
      subject: `'credit-accounts/' || ${tenant}::text`,
      tenant,
      audit:
        type === "credit_account.updated"
          ? {
              category: "configuration",
              targetType: "credit_account",
              recordId: `${tenant}::text`,
              summary: "'changed the low-balance threshold'",
            }
          : false,
    });

  /** Mirrors a change on the ledger, one account per tenant, when installed. */
  const post = (tenant: string, transaction: string, signed: string): string =>
    ledger === undefined
      ? NOTHING
      : `perform ${fn("credit_post")}(${tenant}, ${transaction}, ${signed});`;

  const ledgerPost =
    ledger === undefined
      ? ""
      : `
-- Posts a credit change on the ledger: the tenant's credit balance account
-- against the credits pool, in units at the module's precision. Internal.
create or replace function ${fn("credit_post")}(tenant ${id}, transaction_id uuid, amount numeric)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if amount = 0 then
    return;
  end if;
  perform ${ledger.fn("ledger_post")}(credit_post.tenant, 'credits.changed',
    jsonb_build_array(
      jsonb_build_object('account', ${ledger.fn("ledger_account_for")}(credit_post.tenant, 'credit_balance', 'credits:balance', 'Credits', 'credit', ${String(decimalsOf(ctx))}::smallint,
        null, null, null, false, ${read}, 'credits', null), 'amount', round(credit_post.amount * ${String(scale)})::bigint),
      jsonb_build_object('account', ${ledger.fn("ledger_account_for")}(credit_post.tenant, 'credit_pool', 'credits:pool', 'Credits pool', 'credit', ${String(decimalsOf(ctx))}::smallint,
        null, null, null, true, ${read}, 'credits', null), 'amount', -round(credit_post.amount * ${String(scale)})::bigint)),
    'credit_transactions', credit_post.transaction_id::text, null, 'credits:' || credit_post.transaction_id::text);
end;
$$;
revoke execute on function ${fn("credit_post")}(${id}, uuid, numeric) from public, anon, authenticated;
`;

  const planMatch = entitled
    ? `x.${w("plan")} = '*' or x.${w("plan")} = any (${entitled})`
    : `x.${w("plan")} = '*'`;

  const notify = ctx.installed("notifications")
    ? ctx.notify(
        `jsonb_build_object(
      'type', 'credit_account.low_balance_reached',
      'tenant', credit_low_check.tenant,
      'summary', 'Credits are running low',
      'permission', ${manage},
      'watchers', false,
      'key', 'credits-low:' || credit_low_check.tenant::text || ':' || v_now::text,
      'data', jsonb_build_object('balance', v_balance::text, 'threshold', v_threshold::text)
    )`,
        { indent: "    " },
      )
    : NOTHING;

  const validate = (actions: string): string => `
  if jsonb_typeof(${actions}) = 'string' then
    ${actions} := (${actions} #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(${actions}) is distinct from 'array' or jsonb_array_length(${actions}) = 0
    or exists (select 1 from jsonb_array_elements(${actions}) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    ${invalid("actions must be a non-empty array of { meter, quantity } with a quantity of zero or more")}
  end if;`;

  return `${ledgerPost}
-- The tenant's account row, created on first use and locked for the rest of
-- the transaction, so debits on one tenant run one at a time. Internal.
create or replace function ${fn("credit_lock")}(tenant ${id})
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into ${accounts} (${a("tenant")}) values (credit_lock.tenant) on conflict do nothing;
  perform 1 from ${accounts} x where x.${a("tenant")} = credit_lock.tenant for update;
end;
$$;
revoke execute on function ${fn("credit_lock")}(${id}) from public, anon, authenticated;

-- The allowance that applies to tenant: its own row, else the largest of its
-- plans' rows (plan '*' for every tenant). No row without an allowance.
create or replace function ${fn("credit_allowance_for")}(tenant ${id})
returns table (amount numeric, period text)
language sql
stable
security definer
set search_path = ''
as $$
  select x.${w("amount")}, x.${w("period")} from ${allowances} x
  where x.${w("tenant")} = credit_allowance_for.tenant
     or (x.${w("tenant")} is null and (${planMatch}))
  order by (x.${w("tenant")} is not null) desc, x.${w("amount")} desc
  limit 1
$$;
revoke execute on function ${fn("credit_allowance_for")}(${id}) from public, anon, authenticated;

-- The allowance of the current period that no grant holds yet: amount and
-- window. Reads show it as part of the balance before the first debit of the
-- period writes its grant. Internal.
create or replace function ${fn("credit_pending_allowance")}(tenant ${id})
returns table (amount numeric, starts_at timestamptz, ends_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select al.amount, win.starts_at, win.ends_at
  from ${fn("credit_allowance_for")}(credit_pending_allowance.tenant) al,
    lateral ${usage.fn("usage_window")}(credit_pending_allowance.tenant, al.period) win
  where not exists (
    select 1 from ${grants} x
    where x.${g("tenant")} = credit_pending_allowance.tenant and x.${g("kind")} = 'allowance' and x.${g("periodStart")} = win.starts_at
  )
$$;
revoke execute on function ${fn("credit_pending_allowance")}(${id}) from public, anon, authenticated;

-- What tenant can spend now, the pending allowance included. Internal.
create or replace function ${fn("credit_available")}(tenant ${id})
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select ${available("credit_available.tenant")}
    + coalesce((select p.amount from ${fn("credit_pending_allowance")}(credit_available.tenant) p), 0)
$$;
revoke execute on function ${fn("credit_available")}(${id}) from public, anon, authenticated;

-- Writes a grant with its transaction, ledger posting and event, and clears a
-- low-balance notice once the balance is back over the threshold. Internal.
create or replace function ${fn("credit_grant_add")}(
  tenant ${id},
  kind text,
  amount numeric,
  expires_at timestamptz,
  period_start timestamptz,
  reason text,
  reference_type text,
  reference_id text,
  request_key text,
  fields jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant ${grants}%rowtype;
  v_tx uuid;
begin
  ${hook("before_credit_grant_create", [id, "credit_grant_add.tenant"], ["text", "credit_grant_add.kind"], ["numeric", "credit_grant_add.amount"])}
  insert into ${grants} (${g("tenant")}, ${g("kind")}, ${g("amount")}, ${g("remaining")}, ${g("expiresAt")}, ${g("periodStart")}, ${g("reason")},
    ${g("referenceType")}, ${g("referenceId")}, ${g("requestKey")}, ${g("createdBy")})
  values (credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount, credit_grant_add.amount, credit_grant_add.expires_at,
    credit_grant_add.period_start, credit_grant_add.reason, credit_grant_add.reference_type, credit_grant_add.reference_id,
    credit_grant_add.request_key, auth.uid())
  returning * into v_grant;${writeExtraColumns(grants, extras, "credit_grant_add.fields", `x.${g("id")} = v_grant.${g("id")}`, "v_grant")}
  insert into ${transactions} (${t("tenant")}, ${t("kind")}, ${t("amount")}, ${t("grant")}, ${t("balanceAfter")}, ${t("reason")}, ${t("actor")})
  values (credit_grant_add.tenant, 'grant', credit_grant_add.amount, v_grant.${g("id")}, ${available("credit_grant_add.tenant")}, credit_grant_add.reason, auth.uid())
  returning ${t("id")} into v_tx;
  ${post("credit_grant_add.tenant", "v_tx", "credit_grant_add.amount")}
  ${grantRecord("credit_grant.created", "v_grant", "granted credits")}
  update ${accounts} x set ${a("notifiedAt")} = null, ${a("updatedAt")} = now()
    where x.${a("tenant")} = credit_grant_add.tenant and x.${a("notifiedAt")} is not null
      and ${available("credit_grant_add.tenant")} >= ${threshold("x")};
  ${hook("after_credit_grant_create", ["uuid", `v_grant.${g("id")}`])}
  return v_grant.${g("id")};
end;
$$;
revoke execute on function ${fn("credit_grant_add")}(${id}, text, numeric, timestamptz, timestamptz, text, text, text, text, jsonb) from public, anon, authenticated;

-- Ends an active grant as expired or revoked: what is left of it leaves the
-- balance with an expire or revoke transaction. Internal.
create or replace function ${fn("credit_grant_close")}(grant_id uuid, status text, reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant ${grants}%rowtype;
  v_left numeric;
  v_tx uuid;
begin
  select * into v_grant from ${grants} x where x.${g("id")} = credit_grant_close.grant_id for update;
  if not found or v_grant.${g("status")} <> 'active' then
    return;
  end if;
  v_left := v_grant.${g("remaining")};
  update ${grants} x set ${g("remaining")} = 0, ${g("status")} = credit_grant_close.status
    where x.${g("id")} = v_grant.${g("id")}
    returning * into v_grant;
  if v_left > 0 then
    insert into ${transactions} (${t("tenant")}, ${t("kind")}, ${t("amount")}, ${t("grant")}, ${t("balanceAfter")}, ${t("reason")}, ${t("actor")})
    values (v_grant.${g("tenant")}, case when credit_grant_close.status = 'expired' then 'expire' else 'revoke' end, -v_left, v_grant.${g("id")},
      ${available(`v_grant.${g("tenant")}`)}, credit_grant_close.reason, auth.uid())
    returning ${t("id")} into v_tx;
    ${post(`v_grant.${g("tenant")}`, "v_tx", "-v_left")}
  end if;
  if credit_grant_close.status = 'expired' then
    ${grantRecord("credit_grant.expired", "v_grant", "credits expired")}
  else
    ${grantRecord("credit_grant.revoked", "v_grant", "revoked credits")}
  end if;
end;
$$;
revoke execute on function ${fn("credit_grant_close")}(uuid, text, text) from public, anon, authenticated;

-- Brings tenant's grants up to date under its lock: expires grants past
-- their date and writes the allowance grant of the current period. Internal.
create or replace function ${fn("credit_sync")}(tenant ${id})
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_grant uuid;
  v_pending record;
begin
  for v_grant in
    select x.${g("id")} from ${grants} x
    where x.${g("tenant")} = credit_sync.tenant and x.${g("status")} = 'active' and x.${g("expiresAt")} <= now()
    order by x.${g("expiresAt")}
  loop
    perform ${fn("credit_grant_close")}(v_grant, 'expired', null);
  end loop;
  select * into v_pending from ${fn("credit_pending_allowance")}(credit_sync.tenant);
  if found and v_pending.amount > 0 and v_pending.ends_at > now() then
    perform ${fn("credit_grant_add")}(credit_sync.tenant, 'allowance', v_pending.amount, v_pending.ends_at, v_pending.starts_at,
      null, null, null, null, null);
  end if;
end;
$$;
revoke execute on function ${fn("credit_sync")}(${id}) from public, anon, authenticated;

-- Notifies the tenant's credit managers once when the balance falls under
-- the threshold; a grant that lifts it back over clears the notice. Internal.
create or replace function ${fn("credit_low_check")}(tenant ${id})
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account ${accounts}%rowtype;
  v_balance numeric;
  v_threshold numeric;
  v_now timestamptz := now();
  v_claims text;
begin
  select * into v_account from ${accounts} x where x.${a("tenant")} = credit_low_check.tenant;
  v_threshold := ${threshold("v_account")};
  v_balance := ${available("credit_low_check.tenant")};
  if v_threshold <= 0 or v_balance >= v_threshold or v_account.${a("notifiedAt")} is not null then
    return;
  end if;
  update ${accounts} x set ${a("notifiedAt")} = v_now where x.${a("tenant")} = credit_low_check.tenant
    returning * into v_account;
  ${accountRecord("credit_account.low_balance_reached", "credit_low_check.tenant", "v_account")}
  ${notify}
end;
$$;
revoke execute on function ${fn("credit_low_check")}(${id}) from public, anon, authenticated;

-- Takes amount from tenant's grants, the one that expires first first, as
-- one transaction. The caller holds the lock and has synced. With enforce, a
-- balance short of amount raises quota_exceeded (SQLSTATE BSQ29) and takes
-- nothing; without, the rest is kept as uncovered. Internal.
create or replace function ${fn("credit_debit")}(
  tenant ${id},
  amount numeric,
  meter text,
  quantity numeric,
  kind text,
  reason text,
  request_key text,
  enforce boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_need numeric := credit_debit.amount;
  v_take numeric;
  v_avail numeric;
  v_slices jsonb := '[]'::jsonb;
  v_grant ${grants}%rowtype;
  v_tx ${transactions}%rowtype;
  v_reset timestamptz;
begin
  ${hook("before_credit_account_consume", [id, "credit_debit.tenant"], ["numeric", "credit_debit.amount"], ["text", "credit_debit.meter"])}
  v_avail := ${available("credit_debit.tenant")};
  if credit_debit.enforce and v_avail < credit_debit.amount then
    select p.ends_at into v_reset from ${fn("credit_allowance_for")}(credit_debit.tenant) al,
      lateral ${usage.fn("usage_window")}(credit_debit.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', credit_debit.amount, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', coalesce(credit_debit.meter, 'credits'),
        'limit', v_avail,
        'required', credit_debit.amount,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  for v_grant in
    select * from ${grants} x
    where x.${g("tenant")} = credit_debit.tenant and x.${g("status")} = 'active' and x.${g("remaining")} > 0
      and (x.${g("expiresAt")} is null or x.${g("expiresAt")} > now())
    order by x.${g("expiresAt")} asc nulls last, x.${g("createdAt")}, x.${g("id")}
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_need, v_grant.${g("remaining")});
    update ${grants} x set ${g("remaining")} = x.${g("remaining")} - v_take,
        ${g("status")} = case when x.${g("remaining")} - v_take = 0 then 'exhausted' else x.${g("status")} end
      where x.${g("id")} = v_grant.${g("id")};
    v_slices := v_slices || jsonb_build_object('grantId', v_grant.${g("id")}, 'amount', v_take::text);
    v_need := v_need - v_take;
  end loop;
  insert into ${transactions} (${t("tenant")}, ${t("kind")}, ${t("amount")}, ${t("uncovered")}, ${t("meter")}, ${t("quantity")}, ${t("slices")},
    ${t("balanceAfter")}, ${t("reason")}, ${t("requestKey")}, ${t("actor")})
  values (credit_debit.tenant, credit_debit.kind, -(credit_debit.amount - v_need), v_need, credit_debit.meter, credit_debit.quantity, v_slices,
    ${available("credit_debit.tenant")}, credit_debit.reason, credit_debit.request_key, auth.uid())
  returning * into v_tx;
  ${post("credit_debit.tenant", `v_tx.${t("id")}`, `v_tx.${t("amount")}`)}
  ${ctx.record({
    type: "credit_transaction.consumed",
    payload: `jsonb_build_object('organizationId', v_tx.${t("tenant")}, 'id', v_tx.${t("id")}, 'kind', v_tx.${t("kind")}, 'amount', (-v_tx.${t("amount")})::text,
      'uncovered', v_tx.${t("uncovered")}::text, 'meter', v_tx.${t("meter")}, 'quantity', v_tx.${t("quantity")}::text, 'balance', v_tx.${t("balanceAfter")}::text)`,
    subject: `'credit-transactions/' || v_tx.${t("id")}::text`,
    tenant: `v_tx.${t("tenant")}`,
    audit: false,
  })}
  perform ${fn("credit_low_check")}(credit_debit.tenant);
  ${hook("after_credit_account_consume", ["uuid", `v_tx.${t("id")}`])}
  return ${transactionJson("v_tx")};
end;
$$;
revoke execute on function ${fn("credit_debit")}(${id}, numeric, text, numeric, text, text, text, boolean) from public, anon, authenticated;

-- Prices actions ([{ meter, quantity }]) at the rate card: one line per
-- action, rounded up to the module's precision, and the total. A meter
-- without a rate costs nothing and has priced false. Internal.
create or replace function ${fn("credit_price")}(actions jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with line as (
    select e.n, e.value ->> 'meter' as action_meter, coalesce((e.value ->> 'quantity')::numeric, 1) as action_quantity,
      x.${r("meter")} as rate_meter, x.${r("credits")} as rate_credits, x.${r("per")} as rate_per, x.${r("unit")} as rate_unit, x.${r("label")} as rate_label
    from jsonb_array_elements(credit_price.actions) with ordinality as e(value, n)
    left join ${rates} x on x.${r("meter")} = e.value ->> 'meter'
  ),
  priced as (
    select line.*, case when line.rate_meter is null then 0 else ${up("line.action_quantity * line.rate_credits / line.rate_per")} end as cost
    from line
  )
  select jsonb_build_object(
    'lines', coalesce(jsonb_agg(jsonb_build_object(
      'meter', p.action_meter, 'quantity', p.action_quantity::text,
      'unit', coalesce(p.rate_unit, ${usage.fn("usage_meters")}() -> p.action_meter ->> 'unit'),
      'label', coalesce(p.rate_label, ${usage.fn("usage_meters")}() -> p.action_meter ->> 'label'),
      'rate', p.rate_credits::text, 'per', p.rate_per::text, 'credits', p.cost::text, 'priced', p.rate_meter is not null
    ) order by p.n), '[]'::jsonb),
    'total', coalesce(sum(p.cost), 0)::text)
  from priced p
$$;
revoke execute on function ${fn("credit_price")}(jsonb) from public, anon, authenticated;

-- The balance of tenant: what can be spent now, the grants that hold it
-- (with the current period's allowance before its first use), the threshold,
-- and what each meter used in the current period. The period is the
-- allowance's, or the month without one. Needs credits.read.
create or replace function ${fn("credit_balance")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account ${accounts}%rowtype;
  v_allowance record;
  v_window record;
  v_pending record;
  v_balance numeric;
begin
  if not ${can("credit_balance.tenant", read)} then
    ${forbidden("not allowed to read credits in this tenant")}
  end if;
  select * into v_account from ${accounts} x where x.${a("tenant")} = credit_balance.tenant;
  select * into v_allowance from ${fn("credit_allowance_for")}(credit_balance.tenant);
  select * into v_window from ${usage.fn("usage_window")}(credit_balance.tenant, coalesce(v_allowance.period, 'month'));
  select * into v_pending from ${fn("credit_pending_allowance")}(credit_balance.tenant);
  v_balance := ${fn("credit_available")}(credit_balance.tenant);
  return jsonb_build_object(
    'organizationId', credit_balance.tenant,
    'balance', v_balance::text,
    'threshold', ${threshold("v_account")}::text,
    'low', ${threshold("v_account")} > 0 and v_balance < ${threshold("v_account")},
    'periodStart', v_window.starts_at,
    'periodEnd', v_window.ends_at,
    'allowance', case when v_allowance.amount is null then null else jsonb_build_object(
      'amount', v_allowance.amount::text,
      'period', v_allowance.period,
      'remaining', coalesce(v_pending.amount, (
        select sum(x.${g("remaining")}) from ${grants} x
        where x.${g("tenant")} = credit_balance.tenant and x.${g("kind")} = 'allowance' and x.${g("periodStart")} = v_window.starts_at
          and x.${g("status")} in ('active', 'exhausted')
      ), 0)::text) end,
    'grants', coalesce((
      select jsonb_agg(item order by sort_expires nulls last, sort_created)
      from (
        select jsonb_build_object('id', x.${g("id")}, 'kind', x.${g("kind")}, 'amount', x.${g("amount")}::text, 'remaining', x.${g("remaining")}::text,
            'expiresAt', x.${g("expiresAt")}, 'reason', x.${g("reason")}, 'createdAt', x.${g("createdAt")}) as item,
          x.${g("expiresAt")} as sort_expires, x.${g("createdAt")} as sort_created
        from ${grants} x
        where x.${g("tenant")} = credit_balance.tenant and x.${g("status")} = 'active' and x.${g("remaining")} > 0
          and (x.${g("expiresAt")} is null or x.${g("expiresAt")} > now())
        union all
        select jsonb_build_object('id', null, 'kind', 'allowance', 'amount', v_pending.amount::text, 'remaining', v_pending.amount::text,
            'expiresAt', v_pending.ends_at, 'reason', null, 'createdAt', v_pending.starts_at), v_pending.ends_at, v_pending.starts_at
        where v_pending.amount is not null
      ) held
    ), '[]'::jsonb),
    'meters', coalesce((
      select jsonb_agg(jsonb_build_object('meter', u.meter, 'quantity', u.quantity::text, 'credits', u.credits::text,
          'unit', coalesce(rc.${r("unit")}, ${usage.fn("usage_meters")}() -> u.meter ->> 'unit'),
          'label', coalesce(rc.${r("label")}, ${usage.fn("usage_meters")}() -> u.meter ->> 'label')) order by u.credits desc, u.meter)
      from (
        select x.${t("meter")} as meter, sum(x.${t("quantity")}) as quantity, -sum(x.${t("amount")}) as credits
        from ${transactions} x
        where x.${t("tenant")} = credit_balance.tenant and x.${t("kind")} = 'consume' and x.${t("createdAt")} >= v_window.starts_at
        group by x.${t("meter")}
      ) u
      left join ${rates} rc on rc.${r("meter")} = u.meter
    ), '[]'::jsonb),
    'used', coalesce((
      select -sum(x.${t("amount")}) from ${transactions} x
      where x.${t("tenant")} = credit_balance.tenant and x.${t("kind")} in ('consume', 'adjust') and x.${t("createdAt")} >= v_window.starts_at
    ), 0)::text
  );
end;
$$;
${userGrant(`${fn("credit_balance")}(${id})`)}

-- Prices actions ([{ meter, quantity }]) before running them: the lines and
-- total, the balance, what it would be after, and status: ok, low (after
-- falls under the low-balance threshold) or insufficient (more than the
-- balance). Needs credits.read.
create or replace function ${fn("estimate_credits")}(tenant ${id}, actions jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_price jsonb;
  v_total numeric;
  v_balance numeric;
  v_threshold numeric;
begin
  if not ${can("estimate_credits.tenant", read)} then
    ${forbidden("not allowed to read credits in this tenant")}
  end if;${validate("actions")}
  v_price := ${fn("credit_price")}(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_balance := ${fn("credit_available")}(estimate_credits.tenant);
  select x.${a("threshold")} into v_threshold from ${accounts} x where x.${a("tenant")} = estimate_credits.tenant;
  v_threshold := coalesce(v_threshold, ${String(lowBalance)});
  return v_price || jsonb_build_object(
    'balance', v_balance::text,
    'after', greatest(v_balance - v_total, 0)::text,
    'shortfall', greatest(v_total - v_balance, 0)::text,
    'threshold', v_threshold::text,
    'status', case when v_total > v_balance then 'insufficient'
      when v_threshold > 0 and v_balance - v_total < v_threshold then 'low' else 'ok' end
  );
end;
$$;
${userGrant(`${fn("estimate_credits")}(${id}, jsonb)`)}

-- Records actions ([{ meter, quantity }]) on their usage meters and pays for
-- them in credits, all or none. With enforce, a balance short of the total
-- raises quota_exceeded first and records nothing. idempotency_key is per
-- call: a repeat records and charges nothing. Needs usage.record.
create or replace function ${fn("spend_credits")}(
  tenant ${id},
  actions jsonb,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_price jsonb;
  v_total numeric;
  v_avail numeric;
  v_outcome jsonb;
  v_reset timestamptz;
begin
  if not ${can("spend_credits.tenant", usageRecord)} then
    ${forbidden("not allowed to record usage in this tenant")}
  end if;${validate("actions")}
  perform ${fn("credit_lock")}(spend_credits.tenant);
  perform ${fn("credit_sync")}(spend_credits.tenant);
  v_price := ${fn("credit_price")}(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_avail := ${available("spend_credits.tenant")};
  if ${enforce ? "true" : "false"} and v_total > v_avail and not (idempotency_key is not null and exists (
    select 1 from ${usage.table("events")} e
    where e.${usage.col("events", "tenant")} = spend_credits.tenant
      and e.${usage.col("events", "key")} = spend_credits.idempotency_key || ':' || (actions -> 0 ->> 'meter')
  )) then
    select p.ends_at into v_reset from ${fn("credit_allowance_for")}(spend_credits.tenant) al,
      lateral ${usage.fn("usage_window")}(spend_credits.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', v_total, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', 'credits',
        'limit', v_avail,
        'required', v_total,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  v_outcome := ${usage.fn("record_usage_batch")}(spend_credits.tenant, actions, idempotency_key, false, source, metadata, actor);
  return v_price || jsonb_build_object(
    'recorded', coalesce((v_outcome ->> 'recorded')::boolean, false),
    'balance', ${available("spend_credits.tenant")}::text
  );
end;
$$;
${userGrant(`${fn("spend_credits")}(${id}, jsonb, text, text, jsonb, uuid)`)}

-- Grants credits to tenant: item { kind: top_up or adjustment, amount,
-- expiresAt, reason (required for an adjustment), referenceType,
-- referenceId, requestKey (a repeat returns the first grant) }. For the
-- service role (a payment webhook, a job) or platform staff with
-- credits.grant.
create or replace function ${fn("grant_credits")}(tenant ${id}, item jsonb${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(nullif(item ->> 'kind', ''), 'top_up');
  v_amount numeric := (item ->> 'amount')::numeric;
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_reason text := nullif(trim(item ->> 'reason'), '');
  v_key text := nullif(item ->> 'requestKey', '');
  v_id uuid;
  v_grant ${grants}%rowtype;
begin
  if not ${staff} then
    ${forbidden("only the service role or platform staff grant credits")}
  end if;
  if v_key is not null then
    select * into v_grant from ${grants} x where x.${g("tenant")} = grant_credits.tenant and x.${g("requestKey")} = v_key;
    if found then
      return jsonb_build_object('grant', ${grantJson("v_grant")}, 'balance', ${fn("credit_available")}(grant_credits.tenant)::text);
    end if;
  end if;
  if v_kind not in ('top_up', 'adjustment') then
    ${invalid("kind must be top_up or adjustment; allowances come from set_credit_allowance")}
  end if;
  if v_amount is null or v_amount <= 0 then
    ${invalid("amount must be above zero")}
  end if;
  if v_kind = 'adjustment' and v_reason is null then
    ${invalid("an adjustment needs a reason")}
  end if;
  if v_expires is not null and v_expires <= now() then
    ${invalid("expiresAt must be in the future")}
  end if;
  perform ${fn("credit_lock")}(grant_credits.tenant);
  perform ${fn("credit_sync")}(grant_credits.tenant);
  v_id := ${fn("credit_grant_add")}(grant_credits.tenant, v_kind, ${up("v_amount")}, v_expires, null, v_reason,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), v_key${extras.length > 0 ? ", grant_credits.fields" : ""});
  select * into v_grant from ${grants} x where x.${g("id")} = v_id;
  return jsonb_build_object('grant', ${grantJson("v_grant")}, 'balance', ${fn("credit_available")}(grant_credits.tenant)::text);
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
    ${invalid("a grant needs an amount above zero and a valid expiresAt")}
end;
$$;
${userGrant(`${fn("grant_credits")}(${id}, jsonb${extra.type})`)}

-- Corrects tenant's balance by amount with a reason: above zero grants an
-- adjustment, below zero takes credits away, expiring first, and never below
-- zero. request_key makes a repeat return the first result. Service role or
-- platform staff with credits.grant.
create or replace function ${fn("adjust_credits")}(tenant ${id}, amount numeric, reason text, request_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tx ${transactions}%rowtype;
  v_out jsonb;
begin
  if not ${staff} then
    ${forbidden("only the service role or platform staff adjust credits")}
  end if;
  if nullif(trim(adjust_credits.reason), '') is null then
    ${invalid("an adjustment needs a reason")}
  end if;
  if adjust_credits.amount is null or adjust_credits.amount = 0 then
    ${invalid("amount must not be zero")}
  end if;
  if adjust_credits.amount > 0 then
    return ${fn("grant_credits")}(adjust_credits.tenant, jsonb_build_object('kind', 'adjustment', 'amount', adjust_credits.amount,
      'reason', adjust_credits.reason, 'requestKey', adjust_credits.request_key));
  end if;
  if adjust_credits.request_key is not null then
    select * into v_tx from ${transactions} x where x.${t("tenant")} = adjust_credits.tenant and x.${t("requestKey")} = adjust_credits.request_key;
    if found then
      return jsonb_build_object('transaction', ${transactionJson("v_tx")}, 'balance', ${fn("credit_available")}(adjust_credits.tenant)::text);
    end if;
  end if;
  perform ${fn("credit_lock")}(adjust_credits.tenant);
  perform ${fn("credit_sync")}(adjust_credits.tenant);
  v_out := ${fn("credit_debit")}(adjust_credits.tenant, ${up("-adjust_credits.amount")}, null, null, 'adjust', trim(adjust_credits.reason), adjust_credits.request_key, true);
  return jsonb_build_object('transaction', v_out, 'balance', ${fn("credit_available")}(adjust_credits.tenant)::text);
end;
$$;
${userGrant(`${fn("adjust_credits")}(${id}, numeric, text, text)`)}

-- Revokes a grant, such as a refunded top-up: what is left of it leaves the
-- balance. Service role or platform staff with credits.grant.
create or replace function ${fn("revoke_credit_grant")}(grant_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant ${grants}%rowtype;
begin
  if not ${staff} then
    ${forbidden("only the service role or platform staff revoke credits")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_grant from ${grants} x where x.${g("id")} = revoke_credit_grant.grant_id;`,
    fail("CREDITS_NOT_FOUND", "no such credit grant", "P0002"),
    "guard before lookup",
  )}
  perform ${fn("credit_lock")}(v_grant.${g("tenant")});
  perform ${fn("credit_grant_close")}(v_grant.${g("id")}, 'revoked', nullif(trim(revoke_credit_grant.reason), ''));
  select * into v_grant from ${grants} x where x.${g("id")} = revoke_credit_grant.grant_id;
  return jsonb_build_object('grant', ${grantJson("v_grant")}, 'balance', ${fn("credit_available")}(v_grant.${g("tenant")})::text);
end;
$$;
${userGrant(`${fn("revoke_credit_grant")}(uuid, text)`)}

-- The job that expires grants past their date, up to max_rows tenants a
-- run, and returns how many grants it expired. Reads already leave expired
-- grants out; the job writes their expire transactions and events.
create or replace function ${fn("expire_credits")}(max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${id};
  v_count integer := 0;
  v_before integer;
begin
  for v_tenant in
    select distinct x.${g("tenant")} from ${grants} x
    where x.${g("status")} = 'active' and x.${g("expiresAt")} <= now()
    limit greatest(coalesce(max_rows, 500), 1)
  loop
    select count(*) into v_before from ${grants} x
      where x.${g("tenant")} = v_tenant and x.${g("status")} = 'active' and x.${g("expiresAt")} <= now();
    perform ${fn("credit_lock")}(v_tenant);
    perform ${fn("credit_sync")}(v_tenant);
    v_count := v_count + v_before;
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("expire_credits")}(integer)`)}

-- Tenant's grants, newest first: the active ones, or all with
-- include_closed. Needs credits.read.
create or replace function ${fn("list_credit_grants")}(tenant ${id}, include_closed boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("list_credit_grants.tenant", read)} then
    ${forbidden("not allowed to read credits in this tenant")}
  end if;
  return coalesce((
    select jsonb_agg(${grantJson("x")} order by x.${g("createdAt")} desc, x.${g("id")})
    from ${grants} x
    where x.${g("tenant")} = list_credit_grants.tenant
      and (coalesce(list_credit_grants.include_closed, false) or x.${g("status")} = 'active')
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_credit_grants")}(${id}, boolean)`)}

-- Tenant's credit history, newest first: grants, consumption, adjustments,
-- expiries and revocations, max_rows at a time (default 50, at most 500),
-- before a time for the next page. Needs credits.read.
create or replace function ${fn("list_credit_transactions")}(tenant ${id}, max_rows integer default 50, before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("list_credit_transactions.tenant", read)} then
    ${forbidden("not allowed to read credits in this tenant")}
  end if;
  return coalesce((
    select jsonb_agg(${transactionJson("x")} order by x.${t("createdAt")} desc, x.${t("id")})
    from (
      select * from ${transactions} y
      where y.${t("tenant")} = list_credit_transactions.tenant
        and (list_credit_transactions.before is null or y.${t("createdAt")} < list_credit_transactions.before)
      order by y.${t("createdAt")} desc, y.${t("id")}
      limit least(greatest(coalesce(list_credit_transactions.max_rows, 50), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_credit_transactions")}(${id}, integer, timestamptz)`)}

-- Sets the balance under which tenant's credit managers are notified; null
-- goes back to the module's lowBalance option. Needs credits.manage.
create or replace function ${fn("set_credit_threshold")}(tenant ${id}, threshold numeric, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account ${accounts}%rowtype;
  v_seen timestamptz;
begin
  if not ${can("set_credit_threshold.tenant", manage)} then
    ${forbidden("not allowed to manage credits in this tenant")}
  end if;
  if set_credit_threshold.threshold < 0 then
    ${invalid("threshold must be zero or more")}
  end if;
  select x.${a("updatedAt")} into v_seen from ${accounts} x where x.${a("tenant")} = set_credit_threshold.tenant for update;
  if set_credit_threshold.expected_version is not null and found and v_seen is distinct from set_credit_threshold.expected_version then
    ${fail(STALE_WRITE, "the credit account changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;
  insert into ${accounts} as x (${a("tenant")}, ${a("threshold")}) values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict (${a("tenant")}) do update set ${a("threshold")} = excluded.${a("threshold")}, ${a("notifiedAt")} = null, ${a("updatedAt")} = now()
  returning * into v_account;
  ${accountRecord("credit_account.updated", "set_credit_threshold.tenant", "v_account")}
  perform ${fn("credit_low_check")}(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', ${threshold("v_account")}::text,
    'balance', ${fn("credit_available")}(set_credit_threshold.tenant)::text, 'updatedAt', v_account.${a("updatedAt")});
end;
$$;
${userGrant(`${fn("set_credit_threshold")}(${id}, numeric, timestamptz)`)}

`;
}
