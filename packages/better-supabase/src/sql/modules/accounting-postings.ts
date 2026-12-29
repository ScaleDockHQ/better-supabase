import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { uniqueContributions } from "../contributions.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { fail, misconfigured, userGrant } from "../shared.ts";
import { entryJson, entryReversedRecord } from "./accounting-entries.ts";
import { accountingSql, entryMemoKey } from "./accounting-shared.ts";

/**
 * Whether `autoPost` posts the entries blocks book, or leaves them as drafts
 * for an accountant to post.
 */
function autoPost(ctx: BlockSqlContext): boolean {
  return ctx.option("autoPost") !== false;
}

/**
 * Books the documents of other blocks: `accounting_post_source` turns what a
 * block's lines function returns into an entry, once per document, and
 * `accounting_reverse_source` undoes it.
 */
export function accountingPostingFunctions(ctx: BlockSqlContext): string {
  const settings = ctx.table("settings");
  const accounts = ctx.table("accounts");
  const roles = ctx.table("roles");
  const journals = ctx.table("journals");
  const periods = ctx.table("periods");
  const entries = ctx.table("entries");
  const lines = ctx.table("lines");
  const tx = ctx.of("tax");
  const taxes = tx.table("codes");
  const dimensions = ctx.table("dimensions");
  const values = ctx.table("dimensionValues");
  const s = (column: string): string => ctx.col("settings", column);
  const d = (column: string): string => ctx.col("dimensions", column);
  const v = (column: string): string => ctx.col("dimensionValues", column);
  const a = (column: string): string => ctx.col("accounts", column);
  const r = (column: string): string => ctx.col("roles", column);
  const j = (column: string): string => ctx.col("journals", column);
  const p = (column: string): string => ctx.col("periods", column);
  const e = (column: string): string => ctx.col("entries", column);

  const memoKey = entryMemoKey(
    ctx,
    "nullif(v_doc ->> 'memoKey', '')",
    "case when jsonb_typeof(v_doc -> 'memoParams') = 'object' then v_doc -> 'memoParams' end",
  );

  const l = (column: string): string => ctx.col("lines", column);
  const t = (column: string): string => tx.col("codes", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const sql = accountingSql(ctx);

  const sources = uniqueContributions(
    "accounting",
    ctx.contributions("accounting"),
    (source) => source.source,
  );

  const bookingDate =
    ctx.option("closedPeriods") === "draft"
      ? `case when v_original.${e("id")} is null then v_date else ${fn("accounting_booking_date")}(v_tenant, v_date) end;
  perform ${fn("accounting_continue_periods")}(v_tenant, v_date)`
      : `${fn("accounting_booking_date")}(v_tenant, v_date)`;

  const known = sources.map((source) => sqlString(source.source)).join(", ");

  const dispatch =
    sources.length === 0
      ? ""
      : `v_doc := case accounting_post_source.source_type
${sources.map((source) => `    when ${sqlString(source.source)} then ${source.lines}(accounting_post_source.source_id)`).join("\n")}
  end;
  v_kind := case accounting_post_source.source_type
${sources.map((source) => `    when ${sqlString(source.source)} then ${sqlString(source.journal)}`).join("\n")}
  end;`;

  const unknown = fail(
    "ACCOUNTING_SOURCE_INVALID",
    "no installed block books this source type",
    "22023",
  );

  const account = (where: string): string =>
    `select y.${a("id")} into v_account from ${accounts} y where ${where} and y.${a("tenant")} = v_tenant and y.${a("archivedAt")} is null`;

  const role = (expression: string): string =>
    `select y.${a("id")} into v_account from ${roles} z join ${accounts} y on y.${a("id")} = z.${r("account")}
      where z.${r("tenant")} = v_tenant and z.${r("role")} = ${expression} and y.${a("archivedAt")} is null`;

  return `
-- Opens the fiscal years that follow the last one, twelve monthly periods each,
-- until one covers entry_date, so documents keep booking after year-end. Does
-- nothing before the books' last period, without any period, or for a date more
-- than a year from today.
create or replace function ${fn("accounting_continue_periods")}(tenant ${idType}, entry_date date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_start date;
begin
  if accounting_continue_periods.entry_date > current_date + interval '1 year' then
    return;
  end if;
  loop
    select max(y.${p("endsOn")}) + 1 into v_start from ${periods} y where y.${p("tenant")} = accounting_continue_periods.tenant;
    exit when v_start is null or accounting_continue_periods.entry_date < v_start;
    insert into ${periods} (${p("tenant")}, ${p("fiscalYear")}, ${p("number")}, ${p("startsOn")}, ${p("endsOn")})
    select accounting_continue_periods.tenant, extract(year from v_start)::integer, n,
      (v_start + make_interval(months => n - 1))::date,
      (v_start + make_interval(months => n) - interval '1 day')::date
    from generate_series(1, 12) n
    on conflict (${p("tenant")}, ${p("fiscalYear")}, ${p("number")}) do nothing;
    exit when not found;
  end loop;
end;
$$;
revoke execute on function ${fn("accounting_continue_periods")}(${idType}, date) from public, anon, authenticated;

-- The date a document dated entry_date books on: its own date while its period
-- is open and after the lock date, else the first day after the lock date in
-- the next open period. Without such a period it returns entry_date.
create or replace function ${fn("accounting_booking_date")}(tenant ${idType}, entry_date date)
returns date
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lock date;
  v_period ${periods}%rowtype;
  v_next date;
begin
  perform ${fn("accounting_continue_periods")}(accounting_booking_date.tenant, accounting_booking_date.entry_date);
  select y.${s("lockDate")} into v_lock from ${settings} y where y.${s("tenant")} = accounting_booking_date.tenant;
  select * into v_period from ${periods} y where y.${p("tenant")} = accounting_booking_date.tenant
    and accounting_booking_date.entry_date >= y.${p("startsOn")} and accounting_booking_date.entry_date <= y.${p("endsOn")};
  if not found or (v_period.${p("status")} = 'open' and (v_lock is null or accounting_booking_date.entry_date > v_lock)) then
    return accounting_booking_date.entry_date;
  end if;
  perform ${fn("accounting_continue_periods")}(accounting_booking_date.tenant, current_date);
  select greatest(y.${p("startsOn")}, v_lock + 1) into v_next from ${periods} y
  where y.${p("tenant")} = accounting_booking_date.tenant and y.${p("status")} = 'open'
    and y.${p("endsOn")} > accounting_booking_date.entry_date and (v_lock is null or y.${p("endsOn")} > v_lock)
  order by y.${p("startsOn")} limit 1;
  return coalesce(v_next, accounting_booking_date.entry_date);
end;
$$;
revoke execute on function ${fn("accounting_booking_date")}(${idType}, date) from public, anon, authenticated;

-- Books a block's document once: the block's lines function describes the
-- entry in the document's currency with account roles, and this resolves the
-- roles, tax codes and exchange rates, then saves the entry in the source's
-- journal type and posts it (autoPost). A document dated in a closed period or
-- on or before the lock date books in the next open period (closedPeriods). A document books once until its entry is reversed, so
-- calling it again returns the same entry. Returns null when the organization
-- hasn't set up accounting or the document has nothing to book. A document
-- whose reverses names another source's entry (sourceType, sourceId) books as
-- that entry's reversal: it posts at once, links reverses and marks the entry
-- reversed; with no such entry it books nothing, and a draft is deleted.
create or replace function ${fn("accounting_post_source")}(source_type text, source_id text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc jsonb;
  v_kind text;
  v_tenant ${idType};
  v_settings ${settings}%rowtype;
  v_journal ${journals}%rowtype;
  v_period ${periods}%rowtype;
  v_row ${entries}%rowtype;
  v_original ${entries}%rowtype;
  v_date date;
  v_booked date;
  v_line record;
  v_amount bigint;
  v_functional bigint;
  v_rate numeric;
  v_snapshot numeric;
  v_settles boolean := false;
  v_fx uuid;
  v_currency text;
  v_account uuid;
  v_posting text;
  v_customer_group text;
  v_product_group text;
  v_tax ${taxes}%rowtype;
  v_diff bigint;
  v_largest integer;
  v_accounts uuid[] := '{}';
  v_functionals bigint[] := '{}';
  v_amounts bigint[] := '{}';
  v_currencies text[] := '{}';
  v_rates numeric[] := '{}';
  v_taxes uuid[] := '{}';
  v_parties uuid[] := '{}';
  v_dimensions jsonb[] := '{}';
  v_descriptions text[] := '{}';
begin
  if accounting_post_source.source_type is null or accounting_post_source.source_id is null
    or ${known === "" ? "true" : `accounting_post_source.source_type not in (${known})`} then
    ${unknown}
  end if;
  ${dispatch}
  if v_doc is null or jsonb_typeof(v_doc -> 'lines') is distinct from 'array' then
    return null;
  end if;
  v_tenant := (v_doc ->> 'organizationId')::${idType};
  ${loadRecordUnguarded(`select * into v_settings from ${settings} y where y.${s("tenant")} = v_tenant;`, "return null;", "internal function")}
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'accounting-source:' || v_tenant::text || ':' || accounting_post_source.source_type || ':' || accounting_post_source.source_id, 0));
  select * into v_row from ${entries} y
  where y.${e("tenant")} = v_tenant and y.${e("sourceType")} = accounting_post_source.source_type
    and y.${e("sourceId")} = accounting_post_source.source_id and y.${e("status")} <> 'reversed';
  if found then
    return v_row.${e("id")};
  end if;
  if jsonb_typeof(v_doc -> 'reverses') = 'object' then
    ${loadRecordUnguarded(
      `select * into v_original from ${entries} y
    where y.${e("tenant")} = v_tenant and y.${e("sourceType")} = v_doc -> 'reverses' ->> 'sourceType'
      and y.${e("sourceId")} = v_doc -> 'reverses' ->> 'sourceId' and y.${e("status")} <> 'reversed'
    for update;`,
      "return null;",
      "internal function",
      4,
    )}
    if v_original.${e("status")} = 'draft' then
      delete from ${entries} y where y.${e("id")} = v_original.${e("id")};
      return null;
    end if;
  end if;
  v_date := coalesce((v_doc ->> 'entryDate')::date, current_date);
  v_booked := ${bookingDate};
  v_kind := coalesce(v_doc ->> 'journal', v_kind);
  if coalesce(v_doc ->> 'journalId', '') ~ '^[0-9a-fA-F-]{36}$' then
    select * into v_journal from ${journals} y
    where y.${j("tenant")} = v_tenant and y.${j("id")} = (v_doc ->> 'journalId')::uuid;
  end if;
  if v_journal.${j("id")} is null then
    select * into v_journal from ${journals} y
    where y.${j("tenant")} = v_tenant and y.${j("type")} = v_kind order by y.${j("code")} limit 1;
  end if;
  if v_journal.${j("id")} is null then
    ${misconfigured("ACCOUNTING_JOURNAL_NOT_FOUND", "the organization has no journal of the type this document books in")}
  end if;
  for v_line in select q.value from jsonb_array_elements(v_doc -> 'lines') q loop
    v_amount := coalesce((v_line.value ->> 'debit')::bigint, 0) - coalesce((v_line.value ->> 'credit')::bigint, 0);
    continue when v_amount = 0;
    v_tax := null;
    if v_line.value ->> 'taxCode' is not null then
      select * into v_tax from ${taxes} y
      where y.${t("tenant")} = v_tenant and y.${t("code")} = v_line.value ->> 'taxCode' and y.${t("archivedAt")} is null
      order by y.${t("legalEntity")} nulls first limit 1;
    end if;
    if v_tax.${t("id")} is null and coalesce(v_line.value ->> 'taxRateBps', '') ~ '^[0-9]{1,6}$' then
      select * into v_tax from ${taxes} y
      where y.${t("tenant")} = v_tenant and ${fn("tax_rate_on")}(y.${t("id")}, v_date) = (v_line.value ->> 'taxRateBps')::integer
        and y.${t("type")} = case when v_journal.${j("type")} = 'purchase' then 'purchase' else 'sales' end
        and y.${t("archivedAt")} is null
      order by y.${t("legalEntity")} nulls first, y.${t("code")} limit 1;
    end if;
    v_account := null;
    if v_line.value ->> 'role' in ('tax_payable', 'tax_receivable') and v_tax.${t("id")} is not null then
      v_account := case when v_tax.${t("type")} = 'purchase' then v_tax.${t("purchaseAccount")}
        else coalesce(v_tax.${t("salesAccount")}, v_tax.${t("purchaseAccount")}) end;
      -- A code without an account books to the account of the tax role.
      if v_account is null then
        ${role("v_line.value ->> 'role'")};
      end if;
    elsif coalesce(v_line.value ->> 'accountId', '') ~ '^[0-9a-fA-F-]{36}$' then
      ${account(`y.${a("id")} = (v_line.value ->> 'accountId')::uuid`)};
    elsif v_line.value ->> 'accountCode' is not null then
      ${account(`y.${a("code")} = v_line.value ->> 'accountCode'`)};
    elsif v_line.value ->> 'role' is not null then
      -- The posting setup matrix decides the account of a sales, discount, cost
      -- of goods or purchase line; the role's account is the fallback.
      v_posting := coalesce(nullif(v_line.value ->> 'postingAccount', ''),
        case when v_line.value ->> 'role' = 'revenue' then 'sales'
          when v_line.value ->> 'role' = 'cogs' then 'cogs'
          when v_line.value ->> 'role' = 'expense' and v_journal.${j("type")} = 'purchase' then 'purchase' end);
      if v_posting in ('sales', 'sales_discount', 'cogs', 'purchase') then
        v_customer_group := coalesce(nullif(trim(v_line.value ->> 'customerGroup'), ''), nullif(trim(v_doc ->> 'customerGroup'), ''), '');
        v_product_group := coalesce(nullif(trim(v_line.value ->> 'productGroup'), ''), '');
        v_account := ${fn("accounting_posting_account")}(v_tenant, v_customer_group, v_product_group, v_posting);
        if v_account is null and (v_customer_group <> '' or v_product_group <> '') then
          perform ${fn("accounting_posting_gap")}(v_tenant, v_customer_group, v_product_group, v_posting);
          raise warning 'ACCOUNTING_POSTING_SETUP_MISSING: no posting setup names a % account for customer group "%" and product group "%"; the role account is used', v_posting, v_customer_group, v_product_group;
        end if;
      end if;
      if v_account is null then
        ${role("v_line.value ->> 'role'")};
      end if;
    end if;
    if v_account is null then
      ${role("'suspense'")};
    end if;
    if v_account is null then
      ${misconfigured("ACCOUNTING_ROLE_UNMAPPED", "no account plays the role a document line needs, and no account plays suspense")}
    end if;
    v_currency := upper(coalesce(v_line.value ->> 'currency', v_doc ->> 'currency', v_settings.${s("functionalCurrency")}));
    v_rate := null;
    v_functional := v_amount;
    if v_currency <> v_settings.${s("functionalCurrency")} then
      v_rate := ${fn("accounting_fx_rate")}(v_tenant, v_currency, v_settings.${s("functionalCurrency")}, v_date);
      -- A line that settles another document's open balance (a payment on an
      -- invoice) is carried at the rate snapshot the entry of that document
      -- stored when it was issued; the cash side stays at today's rate, and the
      -- difference goes to fx_gain or fx_loss below.
      v_snapshot := null;
      if jsonb_typeof(v_line.value -> 'settles') = 'object' then
        select z.${l("fxRate")} into v_snapshot from ${lines} z
        join ${entries} n on n.${e("id")} = z.${l("entry")}
        where n.${e("tenant")} = v_tenant and n.${e("sourceType")} = v_line.value -> 'settles' ->> 'sourceType'
          and n.${e("sourceId")} = v_line.value -> 'settles' ->> 'sourceId' and n.${e("status")} = 'posted'
          and z.${l("account")} = v_account and z.${l("currency")} = v_currency and z.${l("fxRate")} is not null
        order by n.${e("entryDate")}, z.${l("position")} limit 1;
        if v_snapshot is not null then
          v_rate := v_snapshot;
          v_settles := true;
        end if;
      end if;
      v_functional := round(v_amount * v_rate)::bigint;
      continue when v_functional = 0;
    end if;
    v_accounts := v_accounts || v_account;
    v_functionals := v_functionals || v_functional;
    v_amounts := v_amounts || v_amount;
    v_currencies := v_currencies || v_currency;
    v_rates := v_rates || v_rate;
    v_taxes := v_taxes || v_tax.${t("id")};
    v_parties := v_parties || case when coalesce(v_line.value ->> 'partyId', '') ~ '^[0-9a-fA-F-]{36}$' then (v_line.value ->> 'partyId')::uuid end;
    v_dimensions := v_dimensions || case when jsonb_typeof(v_line.value -> 'dimensions') = 'object' then v_line.value -> 'dimensions' else '{}'::jsonb end;
    v_descriptions := v_descriptions || left(nullif(trim(v_line.value ->> 'description'), ''), 500);
  end loop;
  if coalesce(array_length(v_accounts, 1), 0) < 2 then
    return null;
  end if;
  select coalesce(sum(u), 0) into v_diff from unnest(v_functionals) u;
  -- A settlement books what the exchange rate moved since the document was
  -- issued as a realized gain (a credit) or loss (a debit).
  if v_settles and v_diff <> 0 then
    ${role("case when v_diff > 0 then 'fx_gain' else 'fx_loss' end").replace("v_account", "v_fx")};
    if v_fx is null then
      ${role("'suspense'").replace("v_account", "v_fx")};
    end if;
    if v_fx is null then
      ${misconfigured("ACCOUNTING_FX_ACCOUNT_MISSING", "no account plays the fx_gain or fx_loss role an exchange difference needs, and no account plays suspense")}
    end if;
    v_accounts := v_accounts || v_fx;
    v_functionals := v_functionals || (-v_diff);
    v_amounts := v_amounts || (-v_diff);
    v_currencies := v_currencies || v_settings.${s("functionalCurrency")}::text;
    v_rates := v_rates || null::numeric;
    v_taxes := v_taxes || null::uuid;
    v_parties := v_parties || null::uuid;
    v_dimensions := v_dimensions || '{}'::jsonb;
    v_descriptions := v_descriptions || 'Realized exchange difference'::text;
    v_diff := 0;
  end if;
  -- Converting each line rounds on its own; the difference goes to the
  -- largest line on the side that is short.
  if v_diff <> 0 then
    select q.n into v_largest from unnest(v_functionals) with ordinality q(amount, n)
    where sign(q.amount) = -sign(v_diff) order by abs(q.amount) desc limit 1;
    if v_largest is null then
      ${fail("ACCOUNTING_ENTRY_UNBALANCED", "the document's lines don't balance", "23514")}
    end if;
    v_functionals[v_largest] := v_functionals[v_largest] - v_diff;
  end if;
  insert into ${entries} (${e("tenant")}, ${e("journal")}, ${e("entryDate")}, ${e("reference")}, ${e("sourceType")}, ${e("sourceId")}, ${e("reverses")}, ${e("memo")}${memoKey.columns}, ${e("createdBy")}, ${e("period")})
  values (v_tenant, v_journal.${j("id")}, v_booked, left(nullif(trim(v_doc ->> 'reference'), ''), 200),
    accounting_post_source.source_type, accounting_post_source.source_id, v_original.${e("id")}, left(nullif(trim(v_doc ->> 'memo'), ''), 2000)${memoKey.values}, auth.uid(),
    (select y.${p("id")} from ${periods} y where y.${p("tenant")} = v_tenant and v_booked >= y.${p("startsOn")} and v_booked <= y.${p("endsOn")}))
  returning * into v_row;
  insert into ${lines} (${l("tenant")}, ${l("entry")}, ${l("position")}, ${l("account")}, ${l("debit")}, ${l("credit")}, ${l("currency")},
    ${l("amountCurrency")}, ${l("fxRate")}, ${l("taxCode")}, ${l("party")}, ${l("dimensions")}, ${l("description")})
  select v_tenant, v_row.${e("id")}, u.n, u.account, greatest(u.functional, 0), greatest(-u.functional, 0), u.currency,
    case when u.rate is null then u.functional else u.amount end, u.rate, u.tax, u.party, u.dimensions, u.description
  from unnest(v_accounts, v_functionals, v_amounts, v_currencies, v_rates, v_taxes, v_parties, v_dimensions, v_descriptions)
    with ordinality u(account, functional, amount, currency, rate, tax, party, dimensions, description, n);
  if v_original.${e("id")} is not null then
    ${ctx.hook("before_accounting_entry_reverse", [["uuid", `v_original.${e("id")}`]])}
    v_row := ${fn("accounting_post")}(v_row.${e("id")});
    update ${entries} y set ${e("status")} = 'reversed', ${e("updatedAt")} = now() where y.${e("id")} = v_original.${e("id")}
    returning * into v_original;
    ${entryReversedRecord(ctx, "v_original", "v_row")}
    ${ctx.hook("after_accounting_entry_reverse", [["uuid", `v_original.${e("id")}`]])}
    return v_row.${e("id")};
  end if;
${
  autoPost(ctx)
    ? `  select * into v_period from ${periods} y where y.${p("id")} = v_row.${e("period")};
  if found and v_period.${p("status")} = 'open'
    and (v_settings.${s("lockDate")} is null or v_booked > v_settings.${s("lockDate")}) then
    perform ${fn("accounting_post")}(v_row.${e("id")});
  end if;
`
    : ""
}  return v_row.${e("id")};
end;
$$;
revoke execute on function ${fn("accounting_post_source")}(text, text) from public, anon, authenticated;

-- Books a document a block didn't book when it happened, such as one from
-- before the organization set up accounting.
-- @bsb-human-only
create or replace function ${fn("post_accounting_source")}(source_type text, source_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_row ${entries}%rowtype;
begin
  v_id := ${fn("accounting_post_source")}(post_accounting_source.source_type, post_accounting_source.source_id);
  if v_id is null then
    return null;
  end if;
  select * into v_row from ${entries} y where y.${e("id")} = v_id;
  if not ${sql.allowed(`v_row.${e("tenant")}`, sql.post)} then
    ${sql.forbidden("ACCOUNTING_ENTRY", "not allowed to post accounting entries")}
  end if;
  return ${entryJson(ctx, "v_row", true)};
end;
$$;
${userGrant(`${fn("post_accounting_source")}(text, text)`)}

-- Undoes the entry of a document a block voided or reversed: deletes a draft,
-- or reverses a posted entry on entry_date (default today). Returns the
-- reversal, or null when there was nothing posted.
create or replace function ${fn("accounting_reverse_source")}(tenant ${idType}, source_type text, source_id text, entry_date date default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${entries}%rowtype;
begin
  ${loadRecordUnguarded(
    `select * into v_row from ${entries} y
  where y.${e("tenant")} = accounting_reverse_source.tenant and y.${e("sourceType")} = accounting_reverse_source.source_type
    and y.${e("sourceId")} = accounting_reverse_source.source_id and y.${e("status")} <> 'reversed'
  for update;`,
    "return null;",
    "internal function",
  )}
  if v_row.${e("status")} = 'draft' then
    delete from ${entries} y where y.${e("id")} = v_row.${e("id")};
    return null;
  end if;
  return (${fn("accounting_reverse")}(v_row.${e("id")},
    ${fn("accounting_booking_date")}(v_row.${e("tenant")}, coalesce(accounting_reverse_source.entry_date, current_date)))).${e("id")};
end;
$$;
revoke execute on function ${fn("accounting_reverse_source")}(${idType}, text, text, date) from public, anon, authenticated;

-- Keeps a dimension value in step with another block's record, such as a
-- project, so its documents can carry it: creates the dimension when it is
-- missing, and sets the value's name and whether it is archived.
create or replace function ${fn("accounting_sync_dimension_value")}(tenant ${idType}, dimension_key text, dimension_name text, code text, value_name text, archived boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dimension uuid;
begin
  insert into ${dimensions} (${d("tenant")}, ${d("key")}, ${d("name")})
  values (accounting_sync_dimension_value.tenant, accounting_sync_dimension_value.dimension_key, accounting_sync_dimension_value.dimension_name)
  on conflict (${d("tenant")}, ${d("key")}) do nothing;
  select y.${d("id")} into v_dimension from ${dimensions} y
  where y.${d("tenant")} = accounting_sync_dimension_value.tenant and y.${d("key")} = accounting_sync_dimension_value.dimension_key;
  insert into ${values} as y (${v("tenant")}, ${v("dimension")}, ${v("code")}, ${v("name")}, ${v("archivedAt")})
  values (accounting_sync_dimension_value.tenant, v_dimension, accounting_sync_dimension_value.code, left(accounting_sync_dimension_value.value_name, 200),
    case when accounting_sync_dimension_value.archived then now() end)
  on conflict (${v("dimension")}, ${v("code")}) do update
    set ${v("name")} = excluded.${v("name")},
      ${v("archivedAt")} = case when accounting_sync_dimension_value.archived then coalesce(y.${v("archivedAt")}, now()) end;
end;
$$;
revoke execute on function ${fn("accounting_sync_dimension_value")}(${idType}, text, text, text, text, boolean) from public, anon, authenticated;
`;
}

/**
 * `accounting_tax_report`: per tax code and report box, the base and the tax of
 * posted entries, sales as credits and purchases as debits.
 */
export function accountingTaxReport(ctx: BlockSqlContext): string {
  const settings = ctx.table("settings");
  const entries = ctx.table("entries");
  const roles = ctx.table("roles");
  const lines = ctx.table("lines");
  const tx = ctx.of("tax");
  const taxes = tx.table("codes");
  const s = (column: string): string => ctx.col("settings", column);
  const e = (column: string): string => ctx.col("entries", column);
  const l = (column: string): string => ctx.col("lines", column);
  const r = (column: string): string => ctx.col("roles", column);
  const t = (column: string): string => tx.col("codes", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;

  return `
-- The tax return of a date range: a line with a tax code counts as tax when it
-- is on the code's account, or for a code without one on an account that plays
-- tax_payable or tax_receivable, and as base otherwise. Sales count credits and
-- purchases debits, so a credit note lowers both.
create or replace function ${fn("accounting_tax_report")}(tenant ${idType}, since date, until date)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with booked as (
    select y.${l("taxCode")} as tax_code, y.${l("credit")} - y.${l("debit")} as net,
      coalesce(y.${l("account")} = (case when w.${t("type")} = 'purchase' then w.${t("purchaseAccount")} else coalesce(w.${t("salesAccount")}, w.${t("purchaseAccount")}) end),
        exists (select 1 from ${roles} q where q.${r("tenant")} = z.${e("tenant")} and q.${r("account")} = y.${l("account")} and q.${r("role")} in ('tax_payable', 'tax_receivable'))) as is_tax
    from ${lines} y join ${entries} z on z.${e("id")} = y.${l("entry")}
    join ${taxes} w on w.${t("id")} = y.${l("taxCode")}
    where z.${e("tenant")} = accounting_tax_report.tenant and z.${e("status")} in ('posted', 'reversed')
      and z.${e("entryDate")} >= accounting_tax_report.since and z.${e("entryDate")} <= accounting_tax_report.until
  ),
  codes as (
    select w.${t("id")} as id, w.${t("code")} as code, w.${t("name")} as name,
      (case when w.${t("type")} = 'purchase' then 'purchase' else 'sales' end) as kind,
      coalesce(${fn("tax_rate_on")}(w.${t("id")}, accounting_tax_report.until), 0) as rate_bps, w.${t("returnBoxes")} as boxes,
      (case when w.${t("type")} = 'purchase' then -1 else 1 end) * coalesce(sum(b.net) filter (where not b.is_tax), 0) as base,
      (case when w.${t("type")} = 'purchase' then -1 else 1 end) * coalesce(sum(b.net) filter (where b.is_tax), 0) as tax
    from booked b join ${taxes} w on w.${t("id")} = b.tax_code
    group by w.${t("id")}
  )
  select jsonb_build_object(
    'organizationId', accounting_tax_report.tenant,
    'since', accounting_tax_report.since,
    'until', accounting_tax_report.until,
    'currency', (select st.${s("functionalCurrency")} from ${settings} st where st.${s("tenant")} = accounting_tax_report.tenant),
    'codes', coalesce((select jsonb_agg(jsonb_build_object('taxCodeId', c.id, 'code', c.code, 'name', c.name, 'kind', c.kind,
      'rateBps', c.rate_bps, 'reportBoxes', to_jsonb(c.boxes), 'base', c.base::text, 'tax', c.tax::text) order by c.code) from codes c), '[]'::jsonb),
    'boxes', coalesce((select jsonb_agg(jsonb_build_object('box', x.box, 'base', x.base::text, 'tax', x.tax::text) order by x.box)
      from (select q.box, sum(c.base) as base, sum(c.tax) as tax from codes c cross join unnest(c.boxes) q(box) group by q.box) x), '[]'::jsonb),
    'salesTax', coalesce((select sum(c.tax) from codes c where c.kind = 'sales'), 0)::text,
    'purchaseTax', coalesce((select sum(c.tax) from codes c where c.kind = 'purchase'), 0)::text,
    'netTax', coalesce((select sum(case when c.kind = 'sales' then c.tax else -c.tax end) from codes c), 0)::text
  )
$$;
${userGrant(`${fn("accounting_tax_report")}(${idType}, date, date)`)}
`;
}
