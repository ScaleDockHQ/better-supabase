import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { loadRecordUnguarded } from "../record-guard.ts";
import { fail, misconfigured, serviceGrant, userGrant } from "../shared.ts";
import { accountingSql } from "./accounting-shared.ts";

/**
 * Exchange rate feeds and unrealized revaluation: `set_accounting_fx_rates`
 * stores a batch of rates from a rate provider, and
 * `revalue_accounting_currencies` posts the period-end adjustment of the open
 * foreign currency balances with its reversal on the first day of the next
 * period. Realized differences are posted by `accounting_post_source`, when a
 * payment settles a document at another rate than the one it was issued at.
 */
export function accountingFxFunctions(ctx: BlockSqlContext): string {
  const settings = ctx.table("settings");
  const accounts = ctx.table("accounts");
  const roles = ctx.table("roles");
  const journals = ctx.table("journals");
  const periods = ctx.table("periods");
  const entries = ctx.table("entries");
  const lines = ctx.table("lines");
  const rates = ctx.table("fxRates");
  const s = (column: string): string => ctx.col("settings", column);
  const a = (column: string): string => ctx.col("accounts", column);
  const r = (column: string): string => ctx.col("roles", column);
  const j = (column: string): string => ctx.col("journals", column);
  const p = (column: string): string => ctx.col("periods", column);
  const e = (column: string): string => ctx.col("entries", column);
  const l = (column: string): string => ctx.col("lines", column);
  const x = (column: string): string => ctx.col("fxRates", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const sql = accountingSql(ctx);
  const { allowed } = sql;

  const role = (name: string): string =>
    `select z.${r("account")} into v_account from ${roles} z join ${accounts} y on y.${a("id")} = z.${r("account")}
      where z.${r("tenant")} = revalue_accounting_currencies.tenant and z.${r("role")} = ${name} and y.${a("archivedAt")} is null`;

  return `
-- Stores a batch of exchange rates, such as one day of a rate provider's feed:
-- a jsonb array of { base, quote, onDate, rate }. A rate already stored for the
-- pair and date stays, so a rate set by hand wins over the feed. Returns how
-- many rates were new.
create or replace function ${fn("set_accounting_fx_rates")}(tenant ${idType}, rates jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb;
  v_base text;
  v_quote text;
  v_count integer := 0;
  v_added integer;
begin
  if not ${allowed("set_accounting_fx_rates.tenant", sql.manage)} then
    ${sql.forbidden("ACCOUNTING_FX_RATE", "not allowed to manage exchange rates")}
  end if;
  if jsonb_typeof(set_accounting_fx_rates.rates) is distinct from 'array' then
    ${sql.invalid("ACCOUNTING_FX_RATE", "rates is an array of base, quote, onDate and rate")}
  end if;
  for v_item in select q.value from jsonb_array_elements(set_accounting_fx_rates.rates) q loop
    v_base := upper(trim(v_item ->> 'base'));
    v_quote := upper(trim(v_item ->> 'quote'));
    if coalesce(v_base, '') !~ '^[A-Z]{3}$' or coalesce(v_quote, '') !~ '^[A-Z]{3}$' or v_base = v_quote
      or coalesce(v_item ->> 'onDate', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item ->> 'rate', '') !~ '^[0-9]+(\\.[0-9]+)?$' or (v_item ->> 'rate')::numeric <= 0 then
      ${sql.invalid("ACCOUNTING_FX_RATE", "a rate needs two different ISO 4217 codes, a date and a positive decimal rate")}
    end if;
    insert into ${rates} (${x("tenant")}, ${x("base")}, ${x("quote")}, ${x("onDate")}, ${x("rate")})
    values (set_accounting_fx_rates.tenant, v_base, v_quote, (v_item ->> 'onDate')::date, (v_item ->> 'rate')::numeric)
    on conflict (${x("tenant")}, ${x("base")}, ${x("quote")}, ${x("onDate")}) do nothing;
    get diagnostics v_added = row_count;
    v_count := v_count + v_added;
  end loop;
  return v_count;
end;
$$;
${userGrant(`${fn("set_accounting_fx_rates")}(${idType}, jsonb)`)}

-- The organizations the rate feed fills: every one with accounting set up and
-- its functional currency. Service role only: the scheduled fetch reads it.
create or replace function ${fn("list_accounting_fx_targets")}()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('organizationId', y.${s("tenant")}, 'functionalCurrency', y.${s("functionalCurrency")})
    order by y.${s("tenant")}), '[]'::jsonb)
  from ${settings} y
$$;
${serviceGrant(`${fn("list_accounting_fx_targets")}()`)}

-- Revalues the open foreign currency balances at the rate on as_of: for each
-- receivable, payable, bank and other reconcilable account and currency, the
-- books hold the functional amount the lines were booked at, and the
-- adjustment brings it to the balance in the currency at the closing rate. One
-- entry in the first general journal, dated as_of, posts the adjustments
-- against the fx_gain and fx_loss accounts, and a reversal posts on
-- reverse_on (default the first day after the period that holds as_of), so the
-- next period starts at the booked rates and a payment settles at its own.
-- Revaluing a date twice returns the first entry. Returns the entry, its
-- reversal and one row per account and currency; entry_id is null when
-- nothing needs adjusting.
-- @bsb-human-only
create or replace function ${fn("revalue_accounting_currencies")}(tenant ${idType}, as_of date, reverse_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_settings ${settings}%rowtype;
  v_period ${periods}%rowtype;
  v_journal uuid;
  v_account uuid;
  v_entry ${entries}%rowtype;
  v_reversal ${entries}%rowtype;
  v_reverse_on date := revalue_accounting_currencies.reverse_on;
  v_row record;
  v_rate numeric;
  v_target bigint;
  v_adjustment bigint;
  v_gain bigint := 0;
  v_loss bigint := 0;
  v_position smallint := 0;
  v_adjustments jsonb := '[]'::jsonb;
  v_lines integer := 0;
begin
  if not ${allowed("revalue_accounting_currencies.tenant", sql.post)} then
    ${sql.forbidden("ACCOUNTING_ENTRY", "not allowed to post accounting entries")}
  end if;
  ${loadRecordUnguarded(`select * into v_settings from ${settings} y where y.${s("tenant")} = revalue_accounting_currencies.tenant;`, fail("ACCOUNTING_SETTING_NOT_FOUND", "accounting isn't set up for this organization; call setup_accounting first", "P0002"), "organization argument")}
  if revalue_accounting_currencies.as_of is null then
    ${sql.invalid("ACCOUNTING_FX_REVALUATION", "a revaluation needs the date to revalue at")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_period from ${periods} y
  where y.${p("tenant")} = revalue_accounting_currencies.tenant
    and revalue_accounting_currencies.as_of between y.${p("startsOn")} and y.${p("endsOn")};`,
    fail(
      "ACCOUNTING_PERIOD_NOT_FOUND",
      "no period covers the date; open its fiscal year first",
      "P0002",
    ),
    "organization argument",
  )}
  v_reverse_on := coalesce(v_reverse_on, v_period.${p("endsOn")} + 1);
  if v_reverse_on <= revalue_accounting_currencies.as_of then
    ${sql.invalid("ACCOUNTING_FX_REVALUATION", "the reversal date must be after the revaluation date")}
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'accounting-fx-revaluation:' || revalue_accounting_currencies.tenant::text || ':' || revalue_accounting_currencies.as_of::text, 0));
  select * into v_entry from ${entries} y
  where y.${e("tenant")} = revalue_accounting_currencies.tenant and y.${e("sourceType")} = 'fx_revaluation'
    and y.${e("sourceId")} = revalue_accounting_currencies.as_of::text and y.${e("reverses")} is null;
  if found then
    select * into v_reversal from ${entries} y where y.${e("reverses")} = v_entry.${e("id")};
    return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
      'reverseOn', v_reversal.${e("entryDate")}, 'entryId', v_entry.${e("id")}, 'reversalId', v_reversal.${e("id")}, 'created', false,
      'adjustments', coalesce((select jsonb_agg(jsonb_build_object('accountId', z.${l("account")}, 'currency', z.${l("currency")},
        'rate', z.${l("fxRate")}::text, 'adjustment', (z.${l("debit")} - z.${l("credit")})::text) order by z.${l("position")})
        from ${lines} z where z.${l("entry")} = v_entry.${e("id")} and z.${l("fxRate")} is not null), '[]'::jsonb));
  end if;
  select y.${j("id")} into v_journal from ${journals} y
  where y.${j("tenant")} = revalue_accounting_currencies.tenant and y.${j("type")} = 'general'
  order by y.${j("code")} limit 1;
  if v_journal is null then
    ${misconfigured("ACCOUNTING_JOURNAL_NOT_FOUND", "a revaluation needs a general journal")}
  end if;
  for v_row in
    select z.${l("account")} as account, z.${l("currency")} as currency, w.${a("code")} as code, w.${a("normalSide")} as normal_side,
      sum(z.${l("amountCurrency")}) as balance, sum(z.${l("debit")}) - sum(z.${l("credit")}) as booked
    from ${lines} z
    join ${entries} n on n.${e("id")} = z.${l("entry")}
    join ${accounts} w on w.${a("id")} = z.${l("account")}
    where n.${e("tenant")} = revalue_accounting_currencies.tenant and n.${e("status")} in ('posted', 'reversed')
      and n.${e("entryDate")} <= revalue_accounting_currencies.as_of
      and z.${l("currency")} <> v_settings.${s("functionalCurrency")}
      and (w.${a("reconcilable")} or exists (
        select 1 from ${roles} q where q.${r("account")} = w.${a("id")} and q.${r("role")} in ('receivable', 'payable', 'bank')))
    group by z.${l("account")}, z.${l("currency")}, w.${a("code")}, w.${a("normalSide")}
    order by w.${a("code")}, z.${l("currency")}
  loop
    v_rate := ${fn("accounting_fx_rate")}(revalue_accounting_currencies.tenant, v_row.currency, v_settings.${s("functionalCurrency")}, revalue_accounting_currencies.as_of);
    v_target := round(v_row.balance * v_rate)::bigint;
    v_adjustment := v_target - v_row.booked;
    continue when v_adjustment = 0;
    if v_lines = 0 then
      insert into ${entries} (${e("tenant")}, ${e("journal")}, ${e("entryDate")}, ${e("sourceType")}, ${e("sourceId")}, ${e("memo")}, ${e("createdBy")})
      values (revalue_accounting_currencies.tenant, v_journal, revalue_accounting_currencies.as_of, 'fx_revaluation',
        revalue_accounting_currencies.as_of::text, 'Unrealized exchange differences at ' || revalue_accounting_currencies.as_of::text, auth.uid())
      returning * into v_entry;
    end if;
    v_lines := v_lines + 1;
    v_position := v_position + 1;
    -- The line keeps the currency and no amount in it: only the functional
    -- value of the balance moves, so later revaluations still see the balance.
    insert into ${lines} (${l("tenant")}, ${l("entry")}, ${l("position")}, ${l("account")}, ${l("debit")}, ${l("credit")}, ${l("currency")},
      ${l("amountCurrency")}, ${l("fxRate")}, ${l("description")})
    values (revalue_accounting_currencies.tenant, v_entry.${e("id")}, v_position, v_row.account, greatest(v_adjustment, 0), greatest(-v_adjustment, 0),
      v_row.currency, 0, v_rate, 'Revaluation of ' || v_row.currency);
    -- Whether the move is a gain depends on the side the account normally
    -- holds: more assets or fewer liabilities is a gain.
    if (v_adjustment > 0) = (v_row.normal_side = 'debit') then
      v_gain := v_gain + abs(v_adjustment);
    else
      v_loss := v_loss + abs(v_adjustment);
    end if;
    v_adjustments := v_adjustments || jsonb_build_object('accountId', v_row.account, 'currency', v_row.currency,
      'rate', v_rate::text, 'adjustment', v_adjustment::text);
  end loop;
  if v_lines = 0 then
    return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
      'reverseOn', v_reverse_on, 'entryId', null, 'reversalId', null, 'created', false, 'adjustments', '[]'::jsonb);
  end if;
  if v_gain > 0 then
    ${role("'fx_gain'")};
    if v_account is null then
      ${misconfigured("ACCOUNTING_FX_ACCOUNT_MISSING", "no account plays the fx_gain or fx_loss role an exchange difference needs")}
    end if;
    v_position := v_position + 1;
    insert into ${lines} (${l("tenant")}, ${l("entry")}, ${l("position")}, ${l("account")}, ${l("debit")}, ${l("credit")}, ${l("currency")}, ${l("amountCurrency")}, ${l("description")})
    values (revalue_accounting_currencies.tenant, v_entry.${e("id")}, v_position, v_account, 0, v_gain, v_settings.${s("functionalCurrency")}, -v_gain, 'Unrealized exchange gain');
  end if;
  if v_loss > 0 then
    ${role("'fx_loss'")};
    if v_account is null then
      ${misconfigured("ACCOUNTING_FX_ACCOUNT_MISSING", "no account plays the fx_gain or fx_loss role an exchange difference needs")}
    end if;
    v_position := v_position + 1;
    insert into ${lines} (${l("tenant")}, ${l("entry")}, ${l("position")}, ${l("account")}, ${l("debit")}, ${l("credit")}, ${l("currency")}, ${l("amountCurrency")}, ${l("description")})
    values (revalue_accounting_currencies.tenant, v_entry.${e("id")}, v_position, v_account, v_loss, 0, v_settings.${s("functionalCurrency")}, v_loss, 'Unrealized exchange loss');
  end if;
  v_entry := ${fn("accounting_post")}(v_entry.${e("id")});
  v_reversal := ${fn("accounting_reverse")}(v_entry.${e("id")}, v_reverse_on);
  return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
    'reverseOn', v_reverse_on, 'entryId', v_entry.${e("id")}, 'reversalId', v_reversal.${e("id")}, 'created', true, 'adjustments', v_adjustments);
end;
$$;
${userGrant(`${fn("revalue_accounting_currencies")}(${idType}, date, date)`)}
`;
}

export const fxContract: readonly BlockSqlContractFunction[] = [
  {
    name: "set_accounting_fx_rates",
    args: ["{id}", "jsonb"],
    returns: "integer",
  },
  { name: "list_accounting_fx_targets", args: [], returns: "jsonb" },
  {
    name: "revalue_accounting_currencies",
    args: ["{id}", "date", "date"],
    returns: "jsonb",
  },
];
