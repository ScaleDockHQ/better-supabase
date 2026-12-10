import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import {
  conflict,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  SERVICE_CALLER,
  writeExtraColumns,
  userGrant,
} from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The keys the rental reads return next to the extra columns. */
export const RENTAL_RESERVED = ["fields"] as const;

/** The length of one unit, in hours. */
const unitHours = (unit: string): string =>
  `(case ${unit} when 'hour' then 1 when 'week' then 168 when 'month' then 720 else 24 end)`;

/**
 * How many units a period takes: started units, or for nights the nights slept
 * (a 15:00 check-in and an 11:00 check-out the next day is one night).
 */
const unitsFor = (unit: string, from: string, to: string): string =>
  `(case when ${unit} = 'night' then greatest(1, round(extract(epoch from (${to} - ${from})) / 86400.0))
    else greatest(1, ceil(extract(epoch from (${to} - ${from})) / 3600.0 / ${unitHours(unit)})) end)::integer`;

/** The memo key of each ledger transaction kind a rental posts. */
const MEMO = {
  "rental.charge": "memo_key => 'rental.charge'",
  "rental.deposit": "memo_key => 'rental.deposit'",
  "rental.deposit_applied": "memo_key => 'rental.deposit_applied'",
  "rental.deposit_refund": "memo_key => 'rental.deposit_refund'",
} as const;

/** The rentals module's functions. */
export function rentalsFunctions(ctx: BlockSqlContext): string {
  const assets = ctx.of("assets");
  const ledger = ctx.of("ledger");
  const rates = ctx.table("rates");
  const rentals = ctx.table("rentals");
  const lines = ctx.table("lines");
  const t = (column: string): string => ctx.col("rates", column);
  const r = (column: string): string => ctx.col("rentals", column);
  const n = (column: string): string => ctx.col("lines", column);
  const as = (column: string): string => assets.col("assets", column);
  const la = (column: string): string => ledger.col("accounts", column);
  const lb = (column: string): string => ledger.col("balances", column);
  const lt = (column: string): string => ledger.col("transactions", column);
  const fn = (name: string): string => ctx.fn(name);
  const assetTable = assets.table("assets");
  const meters = assets.table("meterReadings");
  const mr = (column: string): string => assets.col("meterReadings", column);

  const idType = ctx.idType;
  const extras = ctx.extraColumns("rentals", RENTAL_RESERVED);
  const extra = extraFieldsArg(extras);
  const ops = moduleOperations("rentals");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const e = (name: string): string => ctx.resolved.entityNaming.rename(name);
  const rentalType = ctx.resolved.entities["rental"]?.to.singular ?? "rental";
  const rentalKey = sqlString(e("rentalId"));

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("RENTALS_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const notFound = fail(
    "RENTAL_NOT_FOUND",
    "no such rental you can read",
    "P0002",
  );

  const statusInvalid = (message: string): string =>
    conflict("RENTAL_STATUS_INVALID", message);

  // Ledger accounts, debit positive: the renter's receivable, the deposit the
  // renter paid (a liability, so negative while held), and shared income
  // and cash accounts per currency.
  const receivableCode = (id: string): string =>
    `'rentals.receivable:' || ${id}::text`;

  const depositCode = (id: string): string =>
    `'rentals.deposit:' || ${id}::text`;

  const ownAccount = (
    row: string,
    kind: string,
    code: string,
    name: string,
  ): string =>
    `${ledger.fn("ledger_account_for")}(${row}.${r("tenant")}, '${kind}', ${code}, ${name} || ' ' || ${row}.${r("title")},
      ${row}.${r("currency")}::text, 0::smallint, ${sqlString(rentalType)}, ${row}.${r("id")}::text, null, true, ${read}, 'rentals',
      jsonb_build_object(${rentalKey}, ${row}.${r("id")}))`;

  const receivableAccount = (row: string): string =>
    ownAccount(
      row,
      "rental_receivable",
      receivableCode(`${row}.${r("id")}`),
      "'Rental'",
    );

  const depositAccount = (row: string): string =>
    ownAccount(
      row,
      "rental_deposit",
      depositCode(`${row}.${r("id")}`),
      "'Deposit'",
    );

  const sharedAccount = (row: string, kind: string, name: string): string =>
    `${ledger.fn("ledger_account_for")}(${row}.${r("tenant")}, 'rental_${kind}', 'rentals.${kind}:' || ${row}.${r("currency")}, '${name} ' || ${row}.${r("currency")},
      ${row}.${r("currency")}::text, 0::smallint, null, null, null, true, ${read}, 'rentals', null)`;

  const balanceOf = (row: string, code: string): string =>
    `coalesce((select y.${lb("balance")} from ${ledger.table("accounts")} x join ${ledger.table("balances")} y on y.${lb("account")} = x.${la("id")}
      where x.${la("tenant")} = ${row}.${r("tenant")} and x.${la("code")} = ${code}), 0)`;

  const balanceDue = (row: string): string =>
    balanceOf(row, receivableCode(`${row}.${r("id")}`));

  const depositHeld = (row: string): string =>
    `(-${balanceOf(row, depositCode(`${row}.${r("id")}`))})`;

  const post = (
    row: string,
    kind: keyof typeof MEMO,
    debit: string,
    credit: string,
    amount: string,
    memo: string,
    key: string,
  ): string => `${ledger.fn("ledger_post")}(${row}.${r("tenant")}, '${kind}',
        jsonb_build_array(
          jsonb_build_object('account', ${debit}, 'amount', ${amount}),
          jsonb_build_object('account', ${credit}, 'amount', -(${amount}))),
        'rentals', ${row}.${r("id")}::text, '${memo}', ${key}, null,
        jsonb_build_object(${rentalKey}, ${row}.${r("id")}),
        ${MEMO[kind]}, memo_params => '{}'::jsonb)`;

  const linesTotal = (row: string): string =>
    `coalesce((select sum(y.${n("amount")}) from ${lines} y where y.${n("rental")} = ${row}.${r("id")}), 0)`;

  const rentalJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${r("id")}, 'organizationId', ${row}.${r("tenant")}, 'assetId', ${row}.${r("asset")}, 'kind', ${row}.${r("kind")},
      'partyType', ${row}.${r("partyType")}, 'partyId', ${row}.${r("partyId")}, 'title', ${row}.${r("title")}, 'status', ${row}.${r("status")},
      'startsAt', ${row}.${r("startsAt")}, 'endsAt', ${row}.${r("endsAt")}, 'turnoverMinutes', ${row}.${r("turnoverMinutes")}, 'blockedUntil', ${row}.${r("blockedUntil")},
      'rateId', ${row}.${r("rate")}, 'unit', ${row}.${r("unit")}, 'units', ${row}.${r("units")}, 'unitPrice', ${row}.${r("unitPrice")}::text, 'currency', ${row}.${r("currency")},
      'includedUsage', ${row}.${r("includedUsage")}::text, 'usageUnit', ${row}.${r("usageUnit")}, 'overagePrice', ${row}.${r("overagePrice")}::text,
      'latePrice', ${row}.${r("latePrice")}::text, 'graceMinutes', ${row}.${r("graceMinutes")}, 'fuelPrice', ${row}.${r("fuelPrice")}::text,
      'deposit', ${row}.${r("deposit")}::text, 'depositHeld', case when ${row}.${r("currency")} is null then '0' else ${depositHeld(row)}::text end,
      'total', ${linesTotal(row)}::text, 'balanceDue', case when ${row}.${r("currency")} is null then '0' else ${balanceDue(row)}::text end,
      'checkedOutAt', ${row}.${r("checkedOutAt")}, 'outMeter', ${row}.${r("outMeter")}::text, 'outFuel', ${row}.${r("outFuel")}, 'outNotes', ${row}.${r("outNotes")},
      'returnedAt', ${row}.${r("returnedAt")}, 'inMeter', ${row}.${r("inMeter")}::text, 'inFuel', ${row}.${r("inFuel")}, 'inNotes', ${row}.${r("inNotes")},
      'closedAt', ${row}.${r("closedAt")}, 'cancelledAt', ${row}.${r("cancelledAt")}, 'cancelReason', ${row}.${r("cancelReason")},
      'metadata', ${row}.${r("metadata")}, 'createdBy', ${row}.${r("createdBy")}, 'createdAt', ${row}.${r("createdAt")}, 'updatedAt', ${row}.${r("updatedAt")}${extraFieldsJson(row, extras)})`;

  const rateJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${t("id")}, 'organizationId', ${row}.${t("tenant")}, 'assetId', ${row}.${t("asset")}, 'assetKind', ${row}.${t("assetKind")},
      'name', ${row}.${t("name")}, 'unit', ${row}.${t("unit")}, 'price', ${row}.${t("price")}::text, 'currency', ${row}.${t("currency")}, 'minUnits', ${row}.${t("minUnits")},
      'seasonFrom', ${row}.${t("seasonFrom")}, 'seasonTo', ${row}.${t("seasonTo")}, 'includedUsage', ${row}.${t("includedUsage")}::text, 'usageUnit', ${row}.${t("usageUnit")},
      'overagePrice', ${row}.${t("overagePrice")}::text, 'latePrice', ${row}.${t("latePrice")}::text, 'graceMinutes', ${row}.${t("graceMinutes")},
      'fuelPrice', ${row}.${t("fuelPrice")}::text, 'deposit', ${row}.${t("deposit")}::text, 'turnoverMinutes', ${row}.${t("turnoverMinutes")},
      'active', ${row}.${t("active")}, 'createdAt', ${row}.${t("createdAt")}, 'updatedAt', ${row}.${t("updatedAt")})`;

  const lineJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${n("id")}, 'organizationId', ${row}.${n("tenant")}, 'rentalId', ${row}.${n("rental")}, 'kind', ${row}.${n("kind")},
      'description', ${row}.${n("description")}, 'quantity', ${row}.${n("quantity")}::text, 'unitPrice', ${row}.${n("unitPrice")}::text,
      'amount', ${row}.${n("amount")}::text, 'currency', ${row}.${n("currency")}, 'transactionId', ${row}.${n("transaction")},
      'createdBy', ${row}.${n("createdBy")}, 'createdAt', ${row}.${n("createdAt")})`;

  const rentalRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${r("tenant")}, 'id', ${row}.${r("id")}, 'assetId', ${row}.${r("asset")}, 'kind', ${row}.${r("kind")}, 'partyType', ${row}.${r("partyType")}, 'partyId', ${row}.${r("partyId")}, 'status', ${row}.${r("status")}, 'startsAt', ${row}.${r("startsAt")}, 'endsAt', ${row}.${r("endsAt")}, 'currency', ${row}.${r("currency")})`,
      subject: `'rentals/' || ${row}.${r("id")}::text`,
      tenant: `${row}.${r("tenant")}`,
      audit: {
        category: "billing",
        targetType: "rental",
        recordId: `${row}.${r("id")}::text`,
        targetLabel: `${row}.${r("title")}`,
        summary: `'${summary}'`,
      },
    });

  const rateRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${t("tenant")}, 'id', ${row}.${t("id")}, 'assetId', ${row}.${t("asset")}, 'assetKind', ${row}.${t("assetKind")}, 'unit', ${row}.${t("unit")}, 'price', ${row}.${t("price")}::text, 'currency', ${row}.${t("currency")}, 'active', ${row}.${t("active")})`,
      subject: `'rental-rates/' || ${row}.${t("id")}::text`,
      tenant: `${row}.${t("tenant")}`,
      audit: {
        category: "billing",
        targetType: "rental_rate",
        recordId: `${row}.${t("id")}::text`,
        targetLabel: `${row}.${t("name")}`,
        summary: `'${summary}'`,
      },
    });

  const addLine = (
    row: string,
    kind: string,
    description: string,
    quantity: string,
    unitPrice: string,
    amount: string,
  ): string => `insert into ${lines} (${n("tenant")}, ${n("rental")}, ${n("kind")}, ${n("description")}, ${n("quantity")}, ${n("unitPrice")}, ${n("amount")}, ${n("currency")}, ${n("createdBy")})
    values (${row}.${r("tenant")}, ${row}.${r("id")}, ${kind}, ${description}, ${quantity}, ${unitPrice}, ${amount}, ${row}.${r("currency")}, auth.uid())
    returning * into v_line;
    ${ctx.record({
      type: "rental.line_added",
      payload: `jsonb_build_object('organizationId', v_line.${n("tenant")}, 'id', v_line.${n("rental")}, 'rentalId', v_line.${n("rental")}, 'lineId', v_line.${n("id")}, 'kind', v_line.${n("kind")}, 'amount', v_line.${n("amount")}::text, 'currency', v_line.${n("currency")})`,
      subject: `'rentals/' || v_line.${n("rental")}::text`,
      tenant: `v_line.${n("tenant")}`,
      audit: false,
    })}`;

  /** Another rental or block that holds the asset during [from, to). */
  const overlaps = (
    asset: string,
    self: string,
    from: string,
    to: string,
  ): string =>
    `exists (
      select 1 from ${rentals} o
      where o.${r("asset")} = ${asset} and o.${r("id")} is distinct from ${self}
        and o.${r("status")} in ('reserved', 'checked_out')
        and tstzrange(o.${r("startsAt")}, case when o.${r("status")} = 'checked_out' then greatest(o.${r("blockedUntil")}, now()) else o.${r("blockedUntil")} end, '[)')
          && tstzrange(${from}, ${to}, '[)'))`;

  const lockAsset = (asset: string): string =>
    `perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || ${asset}::text, 0));`;

  const getRental = (id: string, permission: string, lock = false): string => `
  select * into v_row from ${rentals} x where x.${r("id")} = ${id}${lock ? " for update" : ""};
  if not found or not ${can(`v_row.${r("tenant")}`, permission)} then
    ${notFound}
  end if;`;

  const onlyRental = `
  if v_row.${r("kind")} <> 'rental' then
    ${statusInvalid("a block has no renter, charges or handovers")}
  end if;`;

  const rentalKeys = (
    first: "startsAt" | "createdAt",
  ): readonly {
    readonly expr: string;
    readonly dir: "asc" | "desc";
    readonly type: string;
  }[] => [
    { expr: `x.${r(first)}`, dir: "desc", type: "timestamptz" },
    { expr: `x.${r("id")}`, dir: "asc", type: "uuid" },
  ];

  const rentalList = {
    name: "list_rentals",
    from: rentals,
    alias: "x",
    where: [
      `x.${r("tenant")} = list_rentals.tenant`,
      filterAny("status", `x.${r("status")}`),
      filterAny("kind", `x.${r("kind")}`),
      filterAny("assetId", `x.${r("asset")}`, "uuid"),
      filterAny("partyType", `x.${r("partyType")}`),
      filterAny("partyId", `x.${r("partyId")}`),
      `(v_from is null or x.${r("blockedUntil")} > v_from)`,
      `(v_to is null or x.${r("startsAt")} < v_to)`,
      `(v_search is null or x.${r("title")} ilike v_search)`,
    ],
    keys: rentalKeys("startsAt"),
    sorts: {
      startsAt: rentalKeys("startsAt"),
      createdAt: rentalKeys("createdAt"),
    },
    facets: {
      status: `x.${r("status")}`,
      kind: `x.${r("kind")}`,
      assetId: `x.${r("asset")}`,
    },
    rowJson: rentalJson("x"),
    defaultLimit: 100,
    maxLimit: 1000,
    invalid: (message: string) => fail("RENTAL_INVALID", message, "22023"),
  } as const;

  return `
-- Creates or updates a rate. item: { id (to update), assetId or assetKind
-- (a rate for one asset, or for every asset of a kind), name, unit (hour,
-- day, night, week, month), price, currency, minUnits, seasonFrom, seasonTo,
-- includedUsage, usageUnit, overagePrice, latePrice, graceMinutes, fuelPrice,
-- deposit, turnoverMinutes, active }. Money is minor units.
create or replace function ${fn("save_rental_rate")}(tenant ${idType}, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_rental_rate.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_asset uuid := nullif(v_item ->> 'assetId', '')::uuid;
  v_row ${rates}%rowtype;
  v_created boolean := false;
begin
  if not ${can("save_rental_rate.tenant", manage)} then
    ${forbidden("not allowed to manage rentals")}
  end if;
  if v_asset is not null and not exists (
    select 1 from ${assetTable} a where a.${as("id")} = v_asset and a.${as("tenant")} = save_rental_rate.tenant
  ) then
    ${invalid("RENTAL_RATE_INVALID", "the asset is unknown or not in this organization")}
  end if;
  if v_id is null then
    if v_asset is null and nullif(v_item ->> 'assetKind', '') is null then
      ${invalid("RENTAL_RATE_INVALID", "a rate names an asset or an asset kind")}
    end if;
    insert into ${rates} (${t("tenant")}, ${t("asset")}, ${t("assetKind")}, ${t("name")}, ${t("unit")}, ${t("price")}, ${t("currency")})
    values (save_rental_rate.tenant, v_asset, nullif(v_item ->> 'assetKind', ''),
      coalesce(nullif(trim(v_item ->> 'name'), ''), initcap(coalesce(v_item ->> 'unit', 'day')) || ' rate'),
      coalesce(v_item ->> 'unit', 'day'), (v_item ->> 'price')::bigint, v_item ->> 'currency')
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from ${rates} x where x.${t("id")} = v_id and x.${t("tenant")} = save_rental_rate.tenant for update;
    if not found then
      ${fail("RENTAL_RATE_NOT_FOUND", "no such rental rate", "P0002")}
    end if;
  end if;
  update ${rates} x set
      ${t("asset")} = case when v_item ? 'assetId' then v_asset else x.${t("asset")} end,
      ${t("assetKind")} = case when v_item ? 'assetKind' then nullif(v_item ->> 'assetKind', '') else x.${t("assetKind")} end,
      ${t("name")} = coalesce(nullif(trim(v_item ->> 'name'), ''), x.${t("name")}),
      ${t("unit")} = coalesce(v_item ->> 'unit', x.${t("unit")}),
      ${t("price")} = coalesce((v_item ->> 'price')::bigint, x.${t("price")}),
      ${t("currency")} = coalesce(v_item ->> 'currency', x.${t("currency")}),
      ${t("minUnits")} = coalesce((v_item ->> 'minUnits')::integer, x.${t("minUnits")}),
      ${t("seasonFrom")} = case when v_item ? 'seasonFrom' then (v_item ->> 'seasonFrom')::date else x.${t("seasonFrom")} end,
      ${t("seasonTo")} = case when v_item ? 'seasonTo' then (v_item ->> 'seasonTo')::date else x.${t("seasonTo")} end,
      ${t("includedUsage")} = case when v_item ? 'includedUsage' then (v_item ->> 'includedUsage')::numeric else x.${t("includedUsage")} end,
      ${t("usageUnit")} = case when v_item ? 'usageUnit' then nullif(v_item ->> 'usageUnit', '') else x.${t("usageUnit")} end,
      ${t("overagePrice")} = coalesce((v_item ->> 'overagePrice')::bigint, x.${t("overagePrice")}),
      ${t("latePrice")} = coalesce((v_item ->> 'latePrice')::bigint, x.${t("latePrice")}),
      ${t("graceMinutes")} = coalesce((v_item ->> 'graceMinutes')::integer, x.${t("graceMinutes")}),
      ${t("fuelPrice")} = coalesce((v_item ->> 'fuelPrice')::bigint, x.${t("fuelPrice")}),
      ${t("deposit")} = coalesce((v_item ->> 'deposit')::bigint, x.${t("deposit")}),
      ${t("turnoverMinutes")} = coalesce((v_item ->> 'turnoverMinutes')::integer, x.${t("turnoverMinutes")}),
      ${t("active")} = coalesce((v_item ->> 'active')::boolean, x.${t("active")}),
      ${t("updatedAt")} = now()
    where x.${t("id")} = v_row.${t("id")}
    returning * into v_row;
  if v_row.${t("asset")} is null and v_row.${t("assetKind")} is null then
    ${invalid("RENTAL_RATE_INVALID", "a rate names an asset or an asset kind")}
  end if;
  if v_created then
    ${rateRecord("rental_rate.created", "v_row", "created a rental rate")}
  else
    ${rateRecord("rental_rate.updated", "v_row", "updated a rental rate")}
  end if;
  return ${rateJson("v_row")};
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation or not_null_violation then
    ${invalid("RENTAL_RATE_INVALID", "a rate needs a unit of hour, day, night, week or month, a price of zero or more, a currency code and valid dates and amounts")}
end;
$$;
${userGrant(`${fn("save_rental_rate")}(${idType}, jsonb)`)}

-- The organization's rates: those of one asset and of its kind when asset_id
-- is given, active ones only unless include_inactive.
create or replace function ${fn("list_rental_rates")}(tenant ${idType}, asset_id uuid default null, include_inactive boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
begin
  if not ${can("list_rental_rates.tenant", read)} then
    ${forbidden("not allowed to read rentals")}
  end if;
  if list_rental_rates.asset_id is not null then
    select a.${as("kind")} into v_kind from ${assetTable} a
      where a.${as("id")} = list_rental_rates.asset_id and a.${as("tenant")} = list_rental_rates.tenant;
  end if;
  return (
    select coalesce(jsonb_agg(${rateJson("x")} order by x.${t("assetKind")} nulls first, x.${t("unit")}, x.${t("price")}), '[]'::jsonb)
    from ${rates} x
    where x.${t("tenant")} = list_rental_rates.tenant
      and (coalesce(list_rental_rates.include_inactive, false) or x.${t("active")})
      and (list_rental_rates.asset_id is null or x.${t("asset")} = list_rental_rates.asset_id
        or (x.${t("asset")} is null and x.${t("assetKind")} = v_kind))
  );
end;
$$;
${userGrant(`${fn("list_rental_rates")}(${idType}, uuid, boolean)`)}

-- Prices renting an asset from starts_at to ends_at without checking the
-- caller: the given rate, or else the active rate whose season holds the
-- start day: the asset's own before its kind's, a seasonal rate before one
-- for the whole year, then the cheapest. Modules call it; it isn't granted
-- to anyone.
create or replace function ${fn("rental_price")}(tenant ${idType}, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_rate ${rates}%rowtype;
  v_units integer;
begin
  select a.${as("kind")} into v_kind from ${assetTable} a
    where a.${as("id")} = rental_price.asset_id and a.${as("tenant")} = rental_price.tenant;
  select q.* into v_rate
  from ${rates} q
  where q.${t("tenant")} = rental_price.tenant and q.${t("active")}
    and (q.${t("asset")} = rental_price.asset_id or (q.${t("asset")} is null and q.${t("assetKind")} = v_kind))
    and (rental_price.rate_id is null or q.${t("id")} = rental_price.rate_id)
    and (rental_price.rate_id is not null or (
      (q.${t("seasonFrom")} is null or q.${t("seasonFrom")} <= rental_price.starts_at::date)
      and (q.${t("seasonTo")} is null or q.${t("seasonTo")} >= rental_price.starts_at::date)))
  order by (q.${t("asset")} is null), (q.${t("seasonFrom")} is null and q.${t("seasonTo")} is null),
    greatest(${unitsFor(`q.${t("unit")}`, "rental_price.starts_at", "rental_price.ends_at")}, q.${t("minUnits")}) * q.${t("price")},
    q.${t("id")}
  limit 1;
  if not found then
    return null;
  end if;
  v_units := greatest(${unitsFor(`v_rate.${t("unit")}`, "rental_price.starts_at", "rental_price.ends_at")}, v_rate.${t("minUnits")});
  return jsonb_build_object('rateId', v_rate.${t("id")}, 'rateName', v_rate.${t("name")}, 'unit', v_rate.${t("unit")}, 'units', v_units,
    'unitPrice', v_rate.${t("price")}::text, 'amount', (v_units * v_rate.${t("price")})::text, 'currency', v_rate.${t("currency")},
    'includedUsage', (v_rate.${t("includedUsage")} * v_units)::text, 'usageUnit', v_rate.${t("usageUnit")},
    'overagePrice', v_rate.${t("overagePrice")}::text, 'latePrice', v_rate.${t("latePrice")}::text, 'graceMinutes', v_rate.${t("graceMinutes")},
    'fuelPrice', v_rate.${t("fuelPrice")}::text, 'deposit', v_rate.${t("deposit")}::text, 'turnoverMinutes', v_rate.${t("turnoverMinutes")});
end;
$$;
revoke execute on function ${fn("rental_price")}(${idType}, uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

-- The price of renting an asset for a period, as rental_price picks it, and
-- whether the asset is free then.
create or replace function ${fn("quote_rental")}(tenant ${idType}, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_quote jsonb;
begin
  if not ${can("quote_rental.tenant", read)} then
    ${forbidden("not allowed to read rentals")}
  end if;
  if quote_rental.starts_at is null or quote_rental.ends_at is null or quote_rental.ends_at <= quote_rental.starts_at then
    ${invalid("RENTAL_PERIOD_INVALID", "a rental ends after it starts")}
  end if;
  v_quote := ${fn("rental_price")}(quote_rental.tenant, quote_rental.asset_id, quote_rental.starts_at, quote_rental.ends_at, quote_rental.rate_id);
  if v_quote is null then
    ${fail("RENTAL_RATE_NOT_FOUND", "no active rate prices this asset for this period", "P0002")}
  end if;
  return v_quote || jsonb_build_object('available', not ${overlaps(
    "quote_rental.asset_id",
    "null::uuid",
    "quote_rental.starts_at",
    "quote_rental.ends_at + make_interval(mins => (v_quote ->> 'turnoverMinutes')::integer)",
  )});
end;
$$;
${userGrant(`${fn("quote_rental")}(${idType}, uuid, timestamptz, timestamptz, uuid)`)}

-- The assets (of one kind, or any) that are not retired and that no rental
-- or block holds from starts_at to ends_at, by name.
create or replace function ${fn("list_available_rental_assets")}(tenant ${idType}, kind text, starts_at timestamptz, ends_at timestamptz, page_size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("list_available_rental_assets.tenant", read)} then
    ${forbidden("not allowed to read rentals")}
  end if;
  if list_available_rental_assets.starts_at is null or list_available_rental_assets.ends_at is null
    or list_available_rental_assets.ends_at <= list_available_rental_assets.starts_at then
    ${invalid("RENTAL_PERIOD_INVALID", "a rental ends after it starts")}
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q.${as("id")}, 'name', q.${as("name")}, 'kind', q.${as("kind")}) order by q.${as("name")}), '[]'::jsonb)
    from (
      select a.* from ${assetTable} a
      where a.${as("tenant")} = list_available_rental_assets.tenant
        and a.${as("retiredAt")} is null and a.${as("status")} <> 'retired'
        and (list_available_rental_assets.kind is null or a.${as("kind")} = list_available_rental_assets.kind)
        and not ${overlaps(`a.${as("id")}`, "null::uuid", "list_available_rental_assets.starts_at", "list_available_rental_assets.ends_at")}
      order by a.${as("name")}
      limit least(greatest(coalesce(list_available_rental_assets.page_size, 100), 1), 1000)
    ) q
  );
end;
$$;
${userGrant(`${fn("list_available_rental_assets")}(${idType}, text, timestamptz, timestamptz, integer)`)}

-- Rents an asset to a party (a registered subject) from starts_at to ends_at.
-- options: { rateId, unitPrice (overrides the rate's price), deposit,
-- turnoverMinutes, title, metadata, quote (true: a quote that holds nothing
-- until confirm_rental) }. A reservation fails with RENTAL_OVERLAP while
-- another rental or block holds the asset. fields: the extra columns to set.
${extra.drop(fn("create_rental"), `${idType}, uuid, text, text, timestamptz, timestamptz, jsonb`)}
create or replace function ${fn("create_rental")}(tenant ${idType}, asset_id uuid, party_type text, party_id text, starts_at timestamptz, ends_at timestamptz, options jsonb default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_rental.options, '{}'::jsonb);
  v_quote jsonb;
  v_asset text;
  v_row ${rentals}%rowtype;
  v_line ${lines}%rowtype;
  v_turnover integer;
  v_price bigint;
begin
  if not ${can("create_rental.tenant", manage)} then
    ${forbidden("not allowed to manage rentals")}
  end if;
  select a.${as("name")} into v_asset from ${assetTable} a
    where a.${as("id")} = create_rental.asset_id and a.${as("tenant")} = create_rental.tenant and a.${as("retiredAt")} is null;
  if not found then
    ${invalid("RENTAL_ASSET_INVALID", "the asset is unknown, retired or not in this organization")}
  end if;
  if create_rental.party_type is null or create_rental.party_id is null
    or not ${subjectInTenant(ctx, "create_rental.party_type", "create_rental.party_id", "create_rental.tenant")} then
    ${invalid("RENTAL_PARTY_INVALID", "the renter is unknown or not in this organization")}
  end if;
  if create_rental.starts_at is null or create_rental.ends_at is null or create_rental.ends_at <= create_rental.starts_at then
    ${invalid("RENTAL_PERIOD_INVALID", "a rental ends after it starts")}
  end if;
  v_quote := ${fn("rental_price")}(create_rental.tenant, create_rental.asset_id, create_rental.starts_at, create_rental.ends_at, nullif(v_options ->> 'rateId', '')::uuid);
  if v_quote is null then
    ${fail("RENTAL_RATE_NOT_FOUND", "no active rate prices this asset for this period", "P0002")}
  end if;
  v_price := coalesce((v_options ->> 'unitPrice')::bigint, (v_quote ->> 'unitPrice')::bigint);
  v_turnover := coalesce((v_options ->> 'turnoverMinutes')::integer, (v_quote ->> 'turnoverMinutes')::integer);
  if v_price < 0 or v_turnover < 0 or coalesce((v_options ->> 'deposit')::bigint, 0) < 0 then
    ${invalid("RENTAL_TERMS_INVALID", "prices, deposits and turnover are zero or more")}
  end if;
  ${lockAsset("create_rental.asset_id")}
  if not coalesce((v_options ->> 'quote')::boolean, false) and ${overlaps(
    "create_rental.asset_id",
    "null::uuid",
    "create_rental.starts_at",
    "create_rental.ends_at + make_interval(mins => v_turnover)",
  )} then
    ${conflict("RENTAL_OVERLAP", "another rental or block holds this asset in this period")}
  end if;
  insert into ${rentals} (${r("tenant")}, ${r("asset")}, ${r("kind")}, ${r("partyType")}, ${r("partyId")}, ${r("title")}, ${r("status")},
    ${r("startsAt")}, ${r("endsAt")}, ${r("turnoverMinutes")}, ${r("blockedUntil")}, ${r("rate")}, ${r("unit")}, ${r("units")}, ${r("unitPrice")},
    ${r("currency")}, ${r("includedUsage")}, ${r("usageUnit")}, ${r("overagePrice")}, ${r("latePrice")}, ${r("graceMinutes")}, ${r("fuelPrice")},
    ${r("deposit")}, ${r("metadata")}, ${r("createdBy")})
  values (create_rental.tenant, create_rental.asset_id, 'rental', create_rental.party_type, create_rental.party_id,
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_asset, 190) || ' rental'),
    case when coalesce((v_options ->> 'quote')::boolean, false) then 'quote' else 'reserved' end,
    create_rental.starts_at, create_rental.ends_at, v_turnover, create_rental.ends_at + make_interval(mins => v_turnover),
    (v_quote ->> 'rateId')::uuid, v_quote ->> 'unit', (v_quote ->> 'units')::integer, v_price, v_quote ->> 'currency',
    (v_quote ->> 'includedUsage')::numeric, v_quote ->> 'usageUnit', (v_quote ->> 'overagePrice')::bigint, (v_quote ->> 'latePrice')::bigint,
    (v_quote ->> 'graceMinutes')::integer, (v_quote ->> 'fuelPrice')::bigint,
    coalesce((v_options ->> 'deposit')::bigint, (v_quote ->> 'deposit')::bigint),
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;${writeExtraColumns(rentals, extras, "create_rental.fields", `x.${r("id")} = v_row.${r("id")}`, "v_row")}
  ${rentalRecord("rental.created", "v_row", "created a rental")}
  ${addLine("v_row", "'base'", `(v_quote ->> 'rateName')`, `v_row.${r("units")}`, `v_row.${r("unitPrice")}`, `v_row.${r("units")} * v_row.${r("unitPrice")}`)}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("create_rental")}(${idType}, uuid, text, text, timestamptz, timestamptz, jsonb${extra.type})`)}

-- Keeps an asset off rent from starts_at to ends_at, for maintenance, a
-- repair or an owner's stay. Fails with RENTAL_OVERLAP while a rental holds it.
create or replace function ${fn("block_rental_asset")}(tenant ${idType}, asset_id uuid, starts_at timestamptz, ends_at timestamptz, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${rentals}%rowtype;
begin
  if not ${can("block_rental_asset.tenant", manage)} then
    ${forbidden("not allowed to manage rentals")}
  end if;
  if not exists (select 1 from ${assetTable} a where a.${as("id")} = block_rental_asset.asset_id and a.${as("tenant")} = block_rental_asset.tenant) then
    ${invalid("RENTAL_ASSET_INVALID", "the asset is unknown, retired or not in this organization")}
  end if;
  if block_rental_asset.starts_at is null or block_rental_asset.ends_at is null or block_rental_asset.ends_at <= block_rental_asset.starts_at then
    ${invalid("RENTAL_PERIOD_INVALID", "a rental ends after it starts")}
  end if;
  ${lockAsset("block_rental_asset.asset_id")}
  if ${overlaps("block_rental_asset.asset_id", "null::uuid", "block_rental_asset.starts_at", "block_rental_asset.ends_at")} then
    ${conflict("RENTAL_OVERLAP", "another rental or block holds this asset in this period")}
  end if;
  insert into ${rentals} (${r("tenant")}, ${r("asset")}, ${r("kind")}, ${r("title")}, ${r("status")}, ${r("startsAt")}, ${r("endsAt")}, ${r("blockedUntil")}, ${r("createdBy")})
  values (block_rental_asset.tenant, block_rental_asset.asset_id, 'block', coalesce(left(nullif(trim(block_rental_asset.reason), ''), 200), 'Blocked'),
    'reserved', block_rental_asset.starts_at, block_rental_asset.ends_at, block_rental_asset.ends_at, auth.uid())
  returning * into v_row;
  ${rentalRecord("rental.created", "v_row", "blocked an asset")}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("block_rental_asset")}(${idType}, uuid, timestamptz, timestamptz, text)`)}

-- Turns a quote into a reservation that holds the asset.
create or replace function ${fn("confirm_rental")}(rental_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${rentals}%rowtype;
begin${getRental("confirm_rental.rental_id", manage, true)}
  if v_row.${r("status")} <> 'quote' then
    ${statusInvalid("only a quote can be confirmed")}
  end if;
  ${lockAsset(`v_row.${r("asset")}`)}
  if ${overlaps(`v_row.${r("asset")}`, `v_row.${r("id")}`, `v_row.${r("startsAt")}`, `v_row.${r("blockedUntil")}`)} then
    ${conflict("RENTAL_OVERLAP", "another rental or block holds this asset in this period")}
  end if;
  update ${rentals} x set ${r("status")} = 'reserved', ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;
  ${rentalRecord("rental.confirmed", "v_row", "confirmed a rental")}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("confirm_rental")}(uuid)`)}

-- Moves the end of a quote, reservation, rental on the road or block. The
-- base charge is priced again at the rental's unit and price, and the usage
-- allowance grows with it. Fails with RENTAL_OVERLAP when the new period
-- runs into another rental or block.
create or replace function ${fn("extend_rental")}(rental_id uuid, ends_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${rentals}%rowtype;
  v_units integer;
  v_per numeric;
begin${getRental("extend_rental.rental_id", manage, true)}
  if v_row.${r("status")} not in ('quote', 'reserved', 'checked_out') then
    ${statusInvalid("only a quote, a reservation or a rental on the road can be extended")}
  end if;
  if extend_rental.ends_at is null or extend_rental.ends_at <= v_row.${r("startsAt")} then
    ${invalid("RENTAL_PERIOD_INVALID", "a rental ends after it starts")}
  end if;
  ${lockAsset(`v_row.${r("asset")}`)}
  if v_row.${r("status")} <> 'quote' and ${overlaps(
    `v_row.${r("asset")}`,
    `v_row.${r("id")}`,
    `v_row.${r("startsAt")}`,
    `extend_rental.ends_at + make_interval(mins => v_row.${r("turnoverMinutes")})`,
  )} then
    ${conflict("RENTAL_OVERLAP", "another rental or block holds this asset in this period")}
  end if;
  if v_row.${r("kind")} = 'rental' then
    v_per := v_row.${r("includedUsage")} / v_row.${r("units")};
    v_units := greatest(${unitsFor(`v_row.${r("unit")}`, `v_row.${r("startsAt")}`, "extend_rental.ends_at")},
      coalesce((select q.${t("minUnits")} from ${rates} q where q.${t("id")} = v_row.${r("rate")}), 1));
    update ${lines} y set ${n("quantity")} = v_units, ${n("amount")} = v_units * y.${n("unitPrice")}
      where y.${n("rental")} = v_row.${r("id")} and y.${n("kind")} = 'base' and y.${n("transaction")} is null;
  end if;
  update ${rentals} x set ${r("endsAt")} = extend_rental.ends_at,
      ${r("blockedUntil")} = extend_rental.ends_at + make_interval(mins => x.${r("turnoverMinutes")}),
      ${r("units")} = coalesce(v_units, x.${r("units")}),
      ${r("includedUsage")} = case when v_per is null then x.${r("includedUsage")} else v_per * v_units end,
      ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;
  ${rentalRecord("rental.extended", "v_row", "extended a rental")}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("extend_rental")}(uuid, timestamptz)`)}

-- Hands a reserved asset to the renter. handover: { at (default now), meter,
-- fuel (0 to 100), notes }. A meter reading in the rate's usage unit is also
-- stored on the asset. The deposit is received on the rental's deposit
-- account and stays there until the rental closes.
create or replace function ${fn("check_out_rental")}(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${rentals}%rowtype;
  v_handover jsonb := coalesce(check_out_rental.handover, '{}'::jsonb);
  v_at timestamptz;
begin${getRental("check_out_rental.rental_id", manage, true)}${onlyRental}
  if v_row.${r("status")} <> 'reserved' then
    ${statusInvalid("only a reserved rental can be checked out")}
  end if;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    update ${rentals} x set ${r("status")} = 'checked_out', ${r("checkedOutAt")} = v_at,
        ${r("outMeter")} = (v_handover ->> 'meter')::numeric, ${r("outFuel")} = (v_handover ->> 'fuel')::smallint,
        ${r("outNotes")} = nullif(trim(v_handover ->> 'notes'), ''), ${r("updatedAt")} = now()
      where x.${r("id")} = v_row.${r("id")}
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      ${invalid("RENTAL_HANDOVER_INVALID", "a handover has a valid time, a numeric meter and a fuel level from 0 to 100")}
  end;
  if v_row.${r("outMeter")} is not null and v_row.${r("usageUnit")} is not null then
    insert into ${meters} (${mr("tenant")}, ${mr("asset")}, ${mr("unit")}, ${mr("value")}, ${mr("readAt")}, ${mr("reason")})
    values (v_row.${r("tenant")}, v_row.${r("asset")}, v_row.${r("usageUnit")}, v_row.${r("outMeter")}, v_at, 'rental check-out');
  end if;
  if v_row.${r("deposit")} > 0 then
    perform ${post("v_row", "rental.deposit", sharedAccount("v_row", "cash", "Rental cash"), depositAccount("v_row"), `v_row.${r("deposit")}`, "Deposit received", depositCode(`v_row.${r("id")}`))};
  end if;
  ${rentalRecord("rental.checked_out", "v_row", "checked out a rental")}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("check_out_rental")}(uuid, jsonb)`)}

-- Takes the asset back. handover: { at (default now), meter, fuel, notes,
-- damages: [{ description, amount }] }. It adds a late charge per started
-- hour past ends_at and the grace minutes, a usage charge past the included
-- usage, a fuel charge per point below the level it left with, and a line
-- per damage. The rental then waits for close_rental.
create or replace function ${fn("check_in_rental")}(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${rentals}%rowtype;
  v_line ${lines}%rowtype;
  v_handover jsonb := coalesce(check_in_rental.handover, '{}'::jsonb);
  v_at timestamptz;
  v_hours integer;
  v_over numeric;
  v_damage jsonb;
begin${getRental("check_in_rental.rental_id", manage, true)}${onlyRental}
  if v_row.${r("status")} <> 'checked_out' then
    ${statusInvalid("only a rental on the road can be checked in")}
  end if;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    if v_at < v_row.${r("checkedOutAt")} then
      ${invalid("RENTAL_HANDOVER_INVALID", "a return comes after the check-out")}
    end if;
    update ${rentals} x set ${r("status")} = 'returned', ${r("returnedAt")} = v_at,
        ${r("inMeter")} = (v_handover ->> 'meter')::numeric, ${r("inFuel")} = (v_handover ->> 'fuel')::smallint,
        ${r("inNotes")} = nullif(trim(v_handover ->> 'notes'), ''), ${r("updatedAt")} = now()
      where x.${r("id")} = v_row.${r("id")}
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      ${invalid("RENTAL_HANDOVER_INVALID", "a handover has a valid time, a numeric meter and a fuel level from 0 to 100")}
  end;
  if v_row.${r("inMeter")} is not null and v_row.${r("outMeter")} is not null and v_row.${r("inMeter")} < v_row.${r("outMeter")} then
    ${invalid("RENTAL_HANDOVER_INVALID", "the meter reads less than at check-out")}
  end if;
  if v_row.${r("inMeter")} is not null and v_row.${r("usageUnit")} is not null then
    insert into ${meters} (${mr("tenant")}, ${mr("asset")}, ${mr("unit")}, ${mr("value")}, ${mr("readAt")}, ${mr("reason")})
    values (v_row.${r("tenant")}, v_row.${r("asset")}, v_row.${r("usageUnit")}, v_row.${r("inMeter")}, v_at, 'rental check-in');
  end if;
  if v_row.${r("latePrice")} > 0 and v_at > v_row.${r("endsAt")} + make_interval(mins => v_row.${r("graceMinutes")}) then
    v_hours := ceil(extract(epoch from (v_at - v_row.${r("endsAt")})) / 3600.0)::integer;
    ${addLine("v_row", "'late'", "'Late return: ' || v_hours || ' h'", "v_hours", `v_row.${r("latePrice")}`, `v_hours * v_row.${r("latePrice")}`)}
  end if;
  v_over := v_row.${r("inMeter")} - v_row.${r("outMeter")} - coalesce(v_row.${r("includedUsage")}, 0);
  if v_row.${r("overagePrice")} > 0 and v_row.${r("includedUsage")} is not null and v_over > 0 then
    ${addLine("v_row", "'usage'", `'Usage past the allowance: ' || v_over || ' ' || coalesce(v_row.${r("usageUnit")}, '')`, "v_over", `v_row.${r("overagePrice")}`, `round(v_over * v_row.${r("overagePrice")})::bigint`)}
  end if;
  if v_row.${r("fuelPrice")} > 0 and v_row.${r("inFuel")} < v_row.${r("outFuel")} then
    ${addLine("v_row", "'fuel'", `'Refuel: ' || (v_row.${r("outFuel")} - v_row.${r("inFuel")}) || ' points'`, `v_row.${r("outFuel")} - v_row.${r("inFuel")}`, `v_row.${r("fuelPrice")}`, `(v_row.${r("outFuel")} - v_row.${r("inFuel")}) * v_row.${r("fuelPrice")}`)}
  end if;
  for v_damage in select * from jsonb_array_elements(case when jsonb_typeof(v_handover -> 'damages') = 'array' then v_handover -> 'damages' else '[]'::jsonb end) loop
    if nullif(trim(v_damage ->> 'description'), '') is null or coalesce((v_damage ->> 'amount')::bigint, -1) < 0 then
      ${invalid("RENTAL_HANDOVER_INVALID", "a damage has a description and an amount of zero or more")}
    end if;
    ${addLine("v_row", "'damage'", "left(trim(v_damage ->> 'description'), 500)", "1", "(v_damage ->> 'amount')::bigint", "(v_damage ->> 'amount')::bigint")}
  end loop;
  ${rentalRecord("rental.returned", "v_row", "checked in a rental")}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("check_in_rental")}(uuid, jsonb)`)}

-- Adds a charge to an open rental: kind is extra (a child seat, a trailer,
-- linen), cleaning, damage, fee or discount. unit_price is minor units; a
-- discount takes a positive price and subtracts it.
create or replace function ${fn("add_rental_line")}(rental_id uuid, kind text, description text, quantity numeric default 1, unit_price bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${rentals}%rowtype;
  v_line ${lines}%rowtype;
  v_quantity numeric := coalesce(add_rental_line.quantity, 1);
  v_price bigint := coalesce(add_rental_line.unit_price, 0);
begin${getRental("add_rental_line.rental_id", manage, true)}${onlyRental}
  if v_row.${r("status")} in ('closed', 'cancelled') then
    ${statusInvalid("a closed or cancelled rental takes no more charges")}
  end if;
  if add_rental_line.kind is null or add_rental_line.kind not in ('extra', 'cleaning', 'damage', 'fee', 'discount') then
    ${invalid("RENTAL_LINE_INVALID", "a charge is an extra, cleaning, damage, fee or discount")}
  end if;
  if nullif(trim(add_rental_line.description), '') is null or v_quantity <= 0 or v_price < 0 then
    ${invalid("RENTAL_LINE_INVALID", "a charge has a description, a quantity above zero and a price of zero or more")}
  end if;
  if add_rental_line.kind = 'discount' then
    v_price := -v_price;
  end if;
  ${addLine("v_row", "add_rental_line.kind", "left(trim(add_rental_line.description), 500)", "v_quantity", "v_price", "round(v_quantity * v_price)::bigint")}
  return ${lineJson("v_line")};
end;
$$;
${userGrant(`${fn("add_rental_line")}(uuid, text, text, numeric, bigint)`)}

-- Closes a returned rental: the charges not yet posted move to the renter's
-- receivable against rental income in one transaction, the deposit pays what
-- it can of the balance when apply_deposit, and the rest of the deposit goes
-- back to the renter.
create or replace function ${fn("close_rental")}(rental_id uuid, apply_deposit boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${rentals}%rowtype;
  v_total bigint;
  v_tx uuid;
  v_held bigint;
  v_apply bigint := 0;
begin${getRental("close_rental.rental_id", manage, true)}${onlyRental}
  if v_row.${r("status")} <> 'returned' then
    ${statusInvalid("only a returned rental can be closed")}
  end if;
  select coalesce(sum(y.${n("amount")}), 0) into v_total from ${lines} y
    where y.${n("rental")} = v_row.${r("id")} and y.${n("transaction")} is null;
  if v_total < 0 then
    ${invalid("RENTAL_LINE_INVALID", "the discounts are more than the charges")}
  end if;
  if v_total > 0 then
    v_tx := ${post("v_row", "rental.charge", receivableAccount("v_row"), sharedAccount("v_row", "income", "Rental income"), "v_total", "Rental charges", `'rentals.charge:' || v_row.${r("id")}::text`)};
    update ${lines} y set ${n("transaction")} = v_tx where y.${n("rental")} = v_row.${r("id")} and y.${n("transaction")} is null;
  end if;
  v_held := ${depositHeld("v_row")};
  if v_held > 0 then
    if coalesce(close_rental.apply_deposit, true) then
      v_apply := least(v_held, greatest(${balanceDue("v_row")}, 0));
    end if;
    if v_apply > 0 then
      perform ${post("v_row", "rental.deposit_applied", depositAccount("v_row"), receivableAccount("v_row"), "v_apply", "Deposit applied", `'rentals.deposit_applied:' || v_row.${r("id")}::text`)};
    end if;
    if v_held - v_apply > 0 then
      perform ${post("v_row", "rental.deposit_refund", depositAccount("v_row"), sharedAccount("v_row", "cash", "Rental cash"), "v_held - v_apply", "Deposit refunded", `'rentals.deposit_refund:' || v_row.${r("id")}::text`)};
    end if;
  end if;
  update ${rentals} x set ${r("status")} = 'closed', ${r("closedAt")} = now(), ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;
  ${rentalRecord("rental.closed", "v_row", "closed a rental")}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("close_rental")}(uuid, boolean)`)}

-- Cancels a quote, reservation or block, which frees the asset. A fee (minor
-- units) is charged to the renter's receivable at once.
create or replace function ${fn("cancel_rental")}(rental_id uuid, reason text default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${rentals}%rowtype;
  v_line ${lines}%rowtype;
  v_fee bigint := coalesce(cancel_rental.fee, 0);
  v_tx uuid;
begin${getRental("cancel_rental.rental_id", manage, true)}
  if v_row.${r("status")} not in ('quote', 'reserved') then
    ${statusInvalid("only a quote, a reservation or a block can be cancelled")}
  end if;
  if v_fee < 0 or (v_fee > 0 and v_row.${r("kind")} = 'block') then
    ${invalid("RENTAL_TERMS_INVALID", "a cancellation fee is zero or more, and a block has none")}
  end if;
  if v_fee > 0 then
    ${addLine("v_row", "'fee'", "'Cancellation fee'", "1", "v_fee", "v_fee")}
    v_tx := ${post("v_row", "rental.charge", receivableAccount("v_row"), sharedAccount("v_row", "income", "Rental income"), "v_fee", "Rental charges", `'rentals.cancellation:' || v_row.${r("id")}::text`)};
    update ${lines} y set ${n("transaction")} = v_tx where y.${n("id")} = v_line.${n("id")};
  end if;
  update ${rentals} x set ${r("status")} = 'cancelled', ${r("cancelledAt")} = now(),
      ${r("cancelReason")} = nullif(trim(cancel_rental.reason), ''), ${r("updatedAt")} = now()
    where x.${r("id")} = v_row.${r("id")}
    returning * into v_row;
  ${rentalRecord("rental.cancelled", "v_row", "cancelled a rental")}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("cancel_rental")}(uuid, text, bigint)`)}

-- Records a payment from the renter against the rental's receivable. With a
-- reference a second call returns the first payment.
create or replace function ${fn("record_rental_payment")}(rental_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${rentals}%rowtype;
  v_key text;
  v_tx uuid;
begin${getRental("record_rental_payment.rental_id", manage)}${onlyRental}
  if record_rental_payment.amount is null or record_rental_payment.amount <= 0 then
    ${invalid("RENTAL_PAYMENT_INVALID", "a payment is more than zero minor units")}
  end if;
  v_key := case when nullif(trim(record_rental_payment.reference), '') is not null
    then 'rentals.payment:' || v_row.${r("id")}::text || ':' || trim(record_rental_payment.reference) end;
  select x.${lt("id")} into v_tx from ${ledger.table("transactions")} x
    where x.${lt("tenant")} = v_row.${r("tenant")} and x.${lt("key")} = v_key;
  if v_tx is null then
    v_tx := ${ledger.fn("ledger_post")}(v_row.${r("tenant")}, 'rental.payment',
      jsonb_build_array(
        jsonb_build_object('account', ${sharedAccount("v_row", "cash", "Rental cash")}, 'amount', record_rental_payment.amount),
        jsonb_build_object('account', ${receivableAccount("v_row")}, 'amount', -record_rental_payment.amount)),
      'rentals', v_row.${r("id")}::text, 'Rental payment', v_key, record_rental_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object(${rentalKey}, v_row.${r("id")}, 'reference', nullif(trim(record_rental_payment.reference), ''))),
      memo_key => 'rental.payment', memo_params => '{}'::jsonb);
    ${ctx.record({
      type: "rental.paid",
      payload: `jsonb_build_object('organizationId', v_row.${r("tenant")}, 'id', v_row.${r("id")}, 'transactionId', v_tx, 'amount', record_rental_payment.amount::text, 'currency', v_row.${r("currency")})`,
      subject: `'rentals/' || v_row.${r("id")}::text`,
      tenant: `v_row.${r("tenant")}`,
      audit: {
        category: "billing",
        targetType: "rental",
        recordId: `v_row.${r("id")}::text`,
        targetLabel: `v_row.${r("title")}`,
        summary: `'recorded a rental payment'`,
      },
    })}
  end if;
  return jsonb_build_object('transactionId', v_tx, 'rentalId', v_row.${r("id")}, 'amount', record_rental_payment.amount::text,
    'currency', v_row.${r("currency")}, 'balanceDue', ${balanceDue("v_row")}::text);
end;
$$;
${userGrant(`${fn("record_rental_payment")}(uuid, bigint, timestamptz, text)`)}

create or replace function ${fn("get_rental")}(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${rentals}%rowtype;
begin${getRental("get_rental.rental_id", read)}
  return ${rentalJson("v_row")};
end;
$$;
${userGrant(`${fn("get_rental")}(uuid)`)}

-- Rentals and blocks, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), from and to (the ones that
-- hold the asset in that window, for a calendar), search, sort, direction,
-- facet, count, limit, after, offset, paged, total, totalCap } (ADR 0749).
create or replace function ${fn("list_rentals")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rentals.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  v_from timestamptz;
  v_to timestamptz;
  ${listDeclare(rentalList)}
begin
  if not ${can("list_rentals.tenant", read)} then
    ${forbidden("not allowed to read rentals")}
  end if;
  begin
    v_from := (v_filters ->> 'from')::timestamptz;
    v_to := (v_filters ->> 'to')::timestamptz;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      ${invalid("RENTAL_INVALID", "from and to are timestamps")}
  end;
  ${listBody(rentalList)}
end;
$$;
${userGrant(`${fn("list_rentals")}(${idType}, jsonb)`)}

-- A rental's charges, oldest first.
create or replace function ${fn("list_rental_lines")}(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${rentals}%rowtype;
begin${getRental("list_rental_lines.rental_id", read)}
  return (
    select coalesce(jsonb_agg(${lineJson("y")} order by y.${n("createdAt")}, y.${n("id")}), '[]'::jsonb)
    from ${lines} y where y.${n("rental")} = v_row.${r("id")}
  );
end;
$$;
${userGrant(`${fn("list_rental_lines")}(uuid)`)}
`;
}
