import type { BlockSqlContext } from "../context.ts";

import { bookSource } from "../accounting-sources-sql.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import {
  conflict,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  SERVICE_CALLER,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The keys the wallet reads return next to the extra columns. */
export const WALLET_RESERVED = ["fields"] as const;

/** The stored-value module's functions. */
export function storedValueFunctions(ctx: BlockSqlContext): string {
  const w = (column: string): string => ctx.col("wallets", column);
  const l = (column: string): string => ctx.col("lots", column);
  const m = (column: string): string => ctx.col("movements", column);
  const wallets = ctx.table("wallets");
  const lots = ctx.table("lots");
  const movements = ctx.table("movements");
  const idType = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const ops = moduleOperations("stored-value");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const redeem = ctx.permission("redeem", ops.redeem);
  const extras = ctx.extraColumns("wallets", WALLET_RESERVED);
  const extra = extraFieldsArg(extras);
  const ledger = ctx.of("ledger");
  const validDays = ctx.number("giftCardValidDays", 0);

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("STORED_VALUE_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const notFound = fail(
    "STORED_VALUE_NOT_FOUND",
    "no such wallet you can use",
    "P0002",
  );

  const hooks = (
    name: string,
    ...args: readonly (readonly [string, string])[]
  ) => ctx.hook(name, args);

  /** The balance of a wallet: what can be spent now. */
  const balance = (wallet: string): string =>
    `(select coalesce(sum(b.${l("remaining")}), 0) from ${lots} b where b.${l("wallet")} = ${wallet} and b.${l("status")} = 'active' and (b.${l("expiresAt")} is null or b.${l("expiresAt")} > now()))`;

  const walletJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${w("id")}, 'organizationId', ${row}.${w("tenant")}, 'partyType', ${row}.${w("partyType")}, 'partyId', ${row}.${w("partyId")},
      'kind', ${row}.${w("kind")}, 'unit', ${row}.${w("unit")}, 'name', ${row}.${w("name")}, 'status', ${row}.${w("status")}, 'codeHint', ${row}.${w("codeHint")},
      'balance', ${balance(`${row}.${w("id")}`)}::text, 'metadata', ${row}.${w("metadata")}, 'createdBy', ${row}.${w("createdBy")},
      'createdAt', ${row}.${w("createdAt")}, 'updatedAt', ${row}.${w("updatedAt")}${extraFieldsJson(row, extras)})`;

  const lotJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${l("id")}, 'organizationId', ${row}.${l("tenant")}, 'walletId', ${row}.${l("wallet")}, 'quantity', ${row}.${l("quantity")}::text,
      'remaining', ${row}.${l("remaining")}::text, 'paid', ${row}.${l("paid")}::text, 'fundingCurrency', ${row}.${l("fundingCurrency")}, 'released', ${row}.${l("released")}::text,
      'refunded', ${row}.${l("refunded")}::text, 'expiresAt', ${row}.${l("expiresAt")}, 'status', ${row}.${l("status")}, 'source', ${row}.${l("source")},
      'referenceType', ${row}.${l("referenceType")}, 'referenceId', ${row}.${l("referenceId")}, 'note', ${row}.${l("note")}, 'createdAt', ${row}.${l("createdAt")})`;

  const movementJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${m("id")}, 'organizationId', ${row}.${m("tenant")}, 'walletId', ${row}.${m("wallet")}, 'lotId', ${row}.${m("lot")}, 'kind', ${row}.${m("kind")},
      'quantity', ${row}.${m("quantity")}::text, 'revenueAmount', ${row}.${m("revenueAmount")}::text, 'refundAmount', ${row}.${m("refundAmount")}::text, 'currency', ${row}.${m("currency")},
      'balanceAfter', ${row}.${m("balanceAfter")}::text, 'referenceType', ${row}.${m("referenceType")}, 'referenceId', ${row}.${m("referenceId")}, 'restores', ${row}.${m("restores")},
      'note', ${row}.${m("note")}, 'actorId', ${row}.${m("actor")}, 'createdAt', ${row}.${m("createdAt")})`;

  const walletRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${w("tenant")}, 'id', ${row}.${w("id")}, 'partyType', ${row}.${w("partyType")}, 'partyId', ${row}.${w("partyId")}, 'kind', ${row}.${w("kind")}, 'unit', ${row}.${w("unit")}, 'status', ${row}.${w("status")})`,
      subject: `'value-wallets/' || ${row}.${w("id")}::text`,
      tenant: `${row}.${w("tenant")}`,
      audit: {
        category: "billing",
        targetType: "value_wallet",
        recordId: `${row}.${w("id")}::text`,
        targetLabel: `${row}.${w("name")}`,
        summary: `'${summary}'`,
      },
    });

  const movementRecord = (
    type: string,
    row: string,
    wallet: string,
    summary: string,
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${m("tenant")}, 'id', ${row}.${m("id")}, 'walletId', ${row}.${m("wallet")}, 'lotId', ${row}.${m("lot")}, 'kind', ${row}.${m("kind")},
        'quantity', ${row}.${m("quantity")}::text, 'unit', ${wallet}.${w("unit")}, 'balance', ${row}.${m("balanceAfter")}::text, 'revenueAmount', ${row}.${m("revenueAmount")}::text,
        'refundAmount', ${row}.${m("refundAmount")}::text, 'currency', ${row}.${m("currency")}, 'referenceType', ${row}.${m("referenceType")}, 'referenceId', ${row}.${m("referenceId")})`,
      subject: `'value-wallets/' || ${row}.${m("wallet")}::text`,
      tenant: `${row}.${m("tenant")}`,
      audit: {
        category: "billing",
        targetType: "value_wallet",
        recordId: `${row}.${m("wallet")}::text`,
        targetLabel: `${wallet}.${w("name")}`,
        summary: `'${summary}'`,
      },
    });

  const book = (source: string, id: string): string =>
    bookSource(ctx, source, id);

  /**
   * Posts a movement on the ledger: the wallet's account against the unit's
   * pool.
   */
  const post = (
    wallet: string,
    movement: string,
    signed: string,
    kind: string,
  ): string => `${ledger.fn("ledger_post")}(${wallet}.${w("tenant")}, 'stored_value.${kind}',
      jsonb_build_array(
        jsonb_build_object('account', ${ledger.fn("ledger_account_for")}(${wallet}.${w("tenant")}, 'stored_value', 'stored-value:' || ${wallet}.${w("id")}::text, 'Stored value', ${wallet}.${w("unit")}, 0::smallint,
          'value_wallets', ${wallet}.${w("id")}::text, null, false, ${read}, 'stored-value', jsonb_build_object('walletId', ${wallet}.${w("id")})), 'amount', ${signed}),
        jsonb_build_object('account', ${ledger.fn("ledger_account_for")}(${wallet}.${w("tenant")}, 'stored_value_pool', 'stored-value:pool:' || ${wallet}.${w("unit")}, 'Stored value pool', ${wallet}.${w("unit")}, 0::smallint,
          null, null, null, true, ${read}, 'stored-value', null), 'amount', -(${signed}))),
      'value_movements', ${movement}::text, null, 'stored-value:' || ${movement}::text, clock_timestamp(), jsonb_build_object('walletId', ${wallet}.${w("id")}))`;

  const walletList = {
    name: "list_value_wallets",
    from: wallets,
    alias: "x",
    where: [
      `x.${w("tenant")} = list_value_wallets.tenant`,
      filterAny("kind", `x.${w("kind")}`),
      filterAny("unit", `x.${w("unit")}`),
      filterAny("status", `x.${w("status")}`),
      filterAny("partyType", `x.${w("partyType")}`),
      filterAny("partyId", `x.${w("partyId")}`),
      `(v_search is null or x.${w("name")} ilike v_search)`,
    ],
    keys: [
      { expr: `x.${w("createdAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${w("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      createdAt: [
        { expr: `x.${w("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${w("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: {
      kind: `x.${w("kind")}`,
      unit: `x.${w("unit")}`,
      status: `x.${w("status")}`,
    },
    rowJson: walletJson("x"),
    defaultLimit: 100,
    maxLimit: 1000,
    invalid: (message: string) =>
      fail("STORED_VALUE_INVALID", message, "22023"),
  } as const;

  const getWallet = (id: string, permission: string, lock = false): string => `
  select * into v_wallet from ${wallets} x where x.${w("id")} = ${id}${lock ? " for update" : ""};
  if not found or not ${can(`v_wallet.${w("tenant")}`, permission)} then
    ${notFound}
  end if;`;

  return `
-- Finds or opens the wallet an item names and returns { walletId, code }. A
-- gift card is always opened new, with a random code that only this call can
-- show: the table keeps its hash and its last four characters. Credits and
-- packs belong to a party, one wallet per party, kind and unit. Internal.
create or replace function ${fn("value_wallet_for")}(tenant ${idType}, item jsonb, fields jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_kind text := item ->> 'kind';
  v_unit text := item ->> 'unit';
  v_type text := nullif(item ->> 'partyType', '');
  v_id text := nullif(item ->> 'partyId', '');
  v_wallet ${wallets}%rowtype;
  v_code text;
begin
  if nullif(item ->> 'walletId', '') is not null then
    ${loadRecordUnguarded(
      `select * into v_wallet from ${wallets} x
      where x.${w("id")} = (item ->> 'walletId')::uuid and x.${w("tenant")} = value_wallet_for.tenant for update;`,
      notFound,
      "internal function",
      4,
    )}
    return jsonb_build_object('walletId', v_wallet.${w("id")}, 'code', null);
  end if;
  if v_kind is null or v_kind not in ('credit', 'pack', 'gift_card') or v_unit is null
    or not (v_unit ~ '^[A-Z]{3}$' or (v_kind = 'pack' and v_unit ~ '^[a-z][a-z0-9_.-]{0,40}$')) then
    ${invalid("STORED_VALUE_INVALID", "a wallet is a credit or gift card in a currency (EUR), or a pack in a currency or a unit key (lesson)")}
  end if;
  if v_type is not null and not ${subjectInTenant(ctx, "v_type", "v_id", "value_wallet_for.tenant")} then
    ${invalid("STORED_VALUE_PARTY_INVALID", "the customer is unknown or not in this organization")}
  end if;
  if v_kind <> 'gift_card' and v_type is null then
    ${invalid("STORED_VALUE_PARTY_INVALID", "a credit or pack belongs to a customer")}
  end if;
  if v_kind <> 'gift_card' then
    select * into v_wallet from ${wallets} x
      where x.${w("tenant")} = value_wallet_for.tenant and x.${w("kind")} = v_kind and x.${w("unit")} = v_unit
        and x.${w("partyType")} = v_type and x.${w("partyId")} = v_id for update;
    if found then
      return jsonb_build_object('walletId', v_wallet.${w("id")}, 'code', null);
    end if;
  else
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  end if;
  insert into ${wallets} (${w("tenant")}, ${w("partyType")}, ${w("partyId")}, ${w("kind")}, ${w("unit")}, ${w("name")}, ${w("codeHash")}, ${w("codeHint")}, ${w("metadata")}, ${w("createdBy")})
  values (value_wallet_for.tenant, v_type, v_id, v_kind, v_unit, coalesce(nullif(trim(item ->> 'name'), ''), left(initcap(replace(v_kind, '_', ' ')) || ' ' || v_unit, 200)),
    case when v_code is null then null else encode(sha256(convert_to(v_code, 'utf8')), 'hex') end,
    case when v_code is null then null else right(v_code, 4) end,
    coalesce(item -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_wallet;${writeExtraColumns(wallets, extras, "value_wallet_for.fields", `x.${w("id")} = v_wallet.${w("id")}`, "v_wallet")}
  ${walletRecord("value_wallet.opened", "v_wallet", "opened a wallet")}
  return jsonb_build_object('walletId', v_wallet.${w("id")}, 'code', case when v_code is null then null else substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4) end);
end;
$$;
revoke execute on function ${fn("value_wallet_for")}(${idType}, jsonb, jsonb) from public, anon, authenticated;

-- Takes quantity out of one lot, as a consume, an expiry or a refund, and
-- returns the movement. The paid share of what leaves is the lot's paid
-- amount times the units removed so far over its quantity, rounded down and
-- differenced, so the shares add up to exactly what was paid. Internal.
create or replace function ${fn("value_lot_remove")}(lot_id uuid, take bigint, kind text, request_key text, slice integer, reference_type text, reference_id text, note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot ${lots}%rowtype;
  v_wallet ${wallets}%rowtype;
  v_move ${movements}%rowtype;
  v_before bigint;
  v_portion bigint;
  v_left bigint;
  v_entry uuid;
begin
  select * into v_lot from ${lots} x where x.${l("id")} = value_lot_remove.lot_id for update;
  select * into v_wallet from ${wallets} x where x.${w("id")} = v_lot.${l("wallet")};
  v_before := v_lot.${l("quantity")} - v_lot.${l("remaining")};
  v_portion := (floor(v_lot.${l("paid")}::numeric * (v_before + value_lot_remove.take) / v_lot.${l("quantity")})
    - floor(v_lot.${l("paid")}::numeric * v_before / v_lot.${l("quantity")}))::bigint;
  v_left := v_lot.${l("remaining")} - value_lot_remove.take;
  update ${lots} x set ${l("remaining")} = v_left,
      ${l("released")} = x.${l("released")} + case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
      ${l("refunded")} = x.${l("refunded")} + case when value_lot_remove.kind = 'refund' then v_portion else 0 end,
      ${l("status")} = case when v_left > 0 then x.${l("status")} when value_lot_remove.kind = 'expire' then 'expired' else 'exhausted' end
    where x.${l("id")} = v_lot.${l("id")};
  insert into ${movements} (${m("tenant")}, ${m("wallet")}, ${m("lot")}, ${m("kind")}, ${m("quantity")}, ${m("revenueAmount")}, ${m("refundAmount")}, ${m("currency")}, ${m("balanceAfter")},
    ${m("referenceType")}, ${m("referenceId")}, ${m("requestKey")}, ${m("slice")}, ${m("note")}, ${m("actor")})
  values (v_lot.${l("tenant")}, v_lot.${l("wallet")}, v_lot.${l("id")}, value_lot_remove.kind, value_lot_remove.take,
    case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
    case when value_lot_remove.kind = 'refund' then v_portion else 0 end, v_lot.${l("fundingCurrency")}, 0,
    value_lot_remove.reference_type, value_lot_remove.reference_id, value_lot_remove.request_key, value_lot_remove.slice, value_lot_remove.note, auth.uid())
  returning * into v_move;
  update ${movements} x set ${m("balanceAfter")} = ${balance(`v_move.${m("wallet")}`)} where x.${m("id")} = v_move.${m("id")} returning * into v_move;
  v_entry := ${post("v_wallet", `v_move.${m("id")}`, "-value_lot_remove.take", "removed")};
  update ${movements} x set ${m("ledgerTransaction")} = v_entry where x.${m("id")} = v_move.${m("id")};
  ${book("stored_value_release", `v_move.${m("id")}`)}
  ${book("stored_value_refund", `v_move.${m("id")}`)}
  if value_lot_remove.kind = 'consume' then
    ${movementRecord("value_movement.consumed", "v_move", "v_wallet", "used stored value")}
  elsif value_lot_remove.kind = 'expire' then
    ${movementRecord("value_movement.expired", "v_move", "v_wallet", "expired stored value")}
  else
    ${movementRecord("value_movement.refunded", "v_move", "v_wallet", "refunded stored value")}
  end if;
  return v_move.${m("id")};
end;
$$;
revoke execute on function ${fn("value_lot_remove")}(uuid, bigint, text, text, integer, text, text, text) from public, anon, authenticated;

-- Issues stored value into a wallet: a new lot, with an optional expiry and
-- the money paid for it. item: { walletId } or { partyType, partyId, kind,
-- unit }, or { kind: 'gift_card', unit } for a new card; quantity (minor
-- units for money, whole units for a pack), expiresAt, paid and fundingCurrency
-- (what the customer paid, in minor units, which books to deferred revenue),
-- source (purchase, grant, adjustment, migration), referenceType, referenceId,
-- requestKey (a repeat returns the first result), note, name, metadata. A new
-- gift card's code is in the result once and never again.
-- @bsb-human-only
create or replace function ${fn("issue_stored_value")}(tenant ${idType}, item jsonb${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_found jsonb;
  v_wallet ${wallets}%rowtype;
  v_lot ${lots}%rowtype;
  v_move ${movements}%rowtype;
  v_qty bigint := (item ->> 'quantity')::bigint;
  v_paid bigint := coalesce((item ->> 'paid')::bigint, 0);
  v_currency text := upper(nullif(item ->> 'fundingCurrency', ''));
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_key text := nullif(item ->> 'requestKey', '');
  v_source text;
  v_entry uuid;
begin
  if not ${can("issue_stored_value.tenant", manage)} then
    ${forbidden("not allowed to manage stored value")}
  end if;
  if v_key is not null then
    select x.* into v_move from ${movements} x
      where x.${m("tenant")} = issue_stored_value.tenant and x.${m("requestKey")} = v_key and x.${m("kind")} = 'issue';
    if found then
      select * into v_wallet from ${wallets} x where x.${w("id")} = v_move.${m("wallet")};
      select * into v_lot from ${lots} x where x.${l("id")} = v_move.${m("lot")};
      return jsonb_build_object('wallet', ${walletJson("v_wallet")}, 'lot', ${lotJson("v_lot")}, 'movement', ${movementJson("v_move")}, 'code', null);
    end if;
  end if;
  if v_qty is null or v_qty <= 0 then
    ${invalid("STORED_VALUE_INVALID", "quantity must be a whole number above zero")}
  end if;
  if v_paid < 0 then
    ${invalid("STORED_VALUE_INVALID", "paid must be zero or more")}
  end if;
  ${hooks("before_stored_value_issue", [idType, "issue_stored_value.tenant"], ["bigint", "v_qty"])}
  v_found := ${fn("value_wallet_for")}(issue_stored_value.tenant, item${extras.length > 0 ? ", issue_stored_value.fields" : ""});
  select * into v_wallet from ${wallets} x where x.${w("id")} = (v_found ->> 'walletId')::uuid for update;
  if v_wallet.${w("status")} <> 'active' then
    ${conflict("STORED_VALUE_WALLET_CLOSED", "the wallet is closed")}
  end if;
  if v_paid > 0 and v_currency is null then
    v_currency := case when v_wallet.${w("unit")} ~ '^[A-Z]{3}$' then v_wallet.${w("unit")} end;
  end if;
  if v_paid > 0 and v_currency is null then
    ${invalid("STORED_VALUE_INVALID", "paid on a pack in units needs fundingCurrency")}
  end if;
  if v_expires is null and v_wallet.${w("kind")} = 'gift_card' and ${validDays} > 0 then
    v_expires := now() + make_interval(days => ${validDays});
  end if;
  v_source := coalesce(nullif(item ->> 'source', ''), case when v_paid > 0 then 'purchase' else 'grant' end);
  insert into ${lots} (${l("tenant")}, ${l("wallet")}, ${l("quantity")}, ${l("remaining")}, ${l("paid")}, ${l("fundingCurrency")}, ${l("expiresAt")}, ${l("source")},
    ${l("referenceType")}, ${l("referenceId")}, ${l("note")}, ${l("createdBy")})
  values (v_wallet.${w("tenant")}, v_wallet.${w("id")}, v_qty, v_qty, v_paid, case when v_paid > 0 then v_currency end, v_expires, v_source,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''), auth.uid())
  returning * into v_lot;
  insert into ${movements} (${m("tenant")}, ${m("wallet")}, ${m("lot")}, ${m("kind")}, ${m("quantity")}, ${m("currency")}, ${m("balanceAfter")}, ${m("referenceType")}, ${m("referenceId")},
    ${m("requestKey")}, ${m("slice")}, ${m("note")}, ${m("actor")})
  values (v_wallet.${w("tenant")}, v_wallet.${w("id")}, v_lot.${l("id")}, 'issue', v_qty, v_lot.${l("fundingCurrency")}, 0, v_lot.${l("referenceType")}, v_lot.${l("referenceId")},
    v_key, 0, v_lot.${l("note")}, auth.uid())
  returning * into v_move;
  update ${movements} x set ${m("balanceAfter")} = ${balance(`v_wallet.${w("id")}`)} where x.${m("id")} = v_move.${m("id")} returning * into v_move;
  v_entry := ${post("v_wallet", `v_move.${m("id")}`, "v_qty", "issued")};
  update ${movements} x set ${m("ledgerTransaction")} = v_entry where x.${m("id")} = v_move.${m("id")};
  ${book("stored_value_issue", `v_move.${m("id")}`)}
  ${movementRecord("value_movement.issued", "v_move", "v_wallet", "issued stored value")}
  ${hooks("after_stored_value_issue", ["uuid", `v_move.${m("id")}`])}
  select * into v_wallet from ${wallets} x where x.${w("id")} = v_wallet.${w("id")};
  return jsonb_build_object('wallet', ${walletJson("v_wallet")}, 'lot', ${lotJson("v_lot")}, 'movement', ${movementJson("v_move")}, 'code', v_found ->> 'code');
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    ${invalid("STORED_VALUE_INVALID", "stored value needs a quantity above zero, a paid amount of zero or more, valid dates and a valid wallet")}
end;
$$;
${userGrant(`${fn("issue_stored_value")}(${idType}, jsonb${extra.type})`)}

-- Spends quantity from a wallet, earliest expiry first. item: { walletId } or
-- { code } (a gift card) or { partyType, partyId, kind, unit }; quantity;
-- referenceType and referenceId (the booking or invoice it pays for);
-- requestKey (a repeat returns the first result); note. Fails with
-- STORED_VALUE_INSUFFICIENT when the usable balance is short, and uses
-- nothing then. A lot that is past its expiry is not spent.
-- @bsb-human-only
create or replace function ${fn("consume_stored_value")}(tenant ${idType}, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet ${wallets}%rowtype;
  v_lot ${lots}%rowtype;
  v_qty bigint := (item ->> 'quantity')::bigint;
  v_key text := nullif(item ->> 'requestKey', '');
  v_left bigint;
  v_take bigint;
  v_slice integer := 0;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_out jsonb := '[]'::jsonb;
  v_kind text := item ->> 'kind';
  v_unit text := item ->> 'unit';
begin
  if not ${can("consume_stored_value.tenant", redeem)} then
    ${forbidden("not allowed to spend stored value")}
  end if;
  ${requireTouched(
    `if nullif(item ->> 'code', '') is not null then
    select * into v_wallet from ${wallets} x
      where x.${w("tenant")} = consume_stored_value.tenant
        and x.${w("codeHash")} = encode(sha256(convert_to(upper(replace(item ->> 'code', '-', '')), 'utf8')), 'hex') for update;
  elsif nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from ${wallets} x
      where x.${w("tenant")} = consume_stored_value.tenant and x.${w("id")} = (item ->> 'walletId')::uuid for update;
  else
    select * into v_wallet from ${wallets} x
      where x.${w("tenant")} = consume_stored_value.tenant and x.${w("kind")} = v_kind and x.${w("unit")} = v_unit
        and x.${w("partyType")} = item ->> 'partyType' and x.${w("partyId")} = item ->> 'partyId' for update;
  end if;`,
    notFound,
  )}
  if v_key is not null and exists (select 1 from ${movements} x where x.${m("tenant")} = v_wallet.${w("tenant")} and x.${m("requestKey")} = v_key and x.${m("kind")} = 'consume') then
    return jsonb_build_object('wallet', ${walletJson("v_wallet")}, 'movements', coalesce((
      select jsonb_agg(${movementJson("y")} order by y.${m("slice")}) from ${movements} y
      where y.${m("tenant")} = v_wallet.${w("tenant")} and y.${m("requestKey")} = v_key and y.${m("kind")} = 'consume'), '[]'::jsonb));
  end if;
  if v_qty is null or v_qty <= 0 then
    ${invalid("STORED_VALUE_INVALID", "quantity must be a whole number above zero")}
  end if;
  if v_wallet.${w("status")} <> 'active' then
    ${conflict("STORED_VALUE_WALLET_CLOSED", "the wallet is closed")}
  end if;
  ${hooks("before_stored_value_consume", ["uuid", `v_wallet.${w("id")}`], ["bigint", "v_qty"])}
  if ${balance(`v_wallet.${w("id")}`)} < v_qty then
    ${conflict("STORED_VALUE_INSUFFICIENT", "the wallet holds less than the quantity asked for")}
  end if;
  v_left := v_qty;
  for v_lot in
    select * from ${lots} x
    where x.${l("wallet")} = v_wallet.${w("id")} and x.${l("status")} = 'active' and x.${l("remaining")} > 0
      and (x.${l("expiresAt")} is null or x.${l("expiresAt")} > now())
    order by x.${l("expiresAt")} nulls last, x.${l("createdAt")}, x.${l("id")}
    for update
  loop
    v_take := least(v_lot.${l("remaining")}, v_left);
    v_id := ${fn("value_lot_remove")}(v_lot.${l("id")}, v_take, 'consume', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;
  select coalesce(jsonb_agg(${movementJson("y")} order by y.${m("slice")}), '[]'::jsonb) into v_out from ${movements} y where y.${m("id")} = any(v_ids);
  ${hooks("after_stored_value_consume", ["uuid", "v_id"])}
  select * into v_wallet from ${wallets} x where x.${w("id")} = v_wallet.${w("id")};
  return jsonb_build_object('wallet', ${walletJson("v_wallet")}, 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    ${invalid("STORED_VALUE_INVALID", "stored value needs a quantity above zero and valid ids")}
end;
$$;
${userGrant(`${fn("consume_stored_value")}(${idType}, jsonb)`)}

-- Takes unused paid value back. item: { walletId } with lotId (one lot) or
-- without (every lot that was paid for), quantity (default all that remains),
-- requestKey, note. Free value is not refundable. The paid share of what is
-- refunded is returned in refundAmount and books as deferred revenue against
-- bank.
-- @bsb-human-only
create or replace function ${fn("refund_stored_value")}(tenant ${idType}, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet ${wallets}%rowtype;
  v_lot ${lots}%rowtype;
  v_want bigint := (item ->> 'quantity')::bigint;
  v_key text := nullif(item ->> 'requestKey', '');
  v_take bigint;
  v_slice integer := 0;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_out jsonb;
begin
  if not ${can("refund_stored_value.tenant", manage)} then
    ${forbidden("not allowed to manage stored value")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_wallet from ${wallets} x
    where x.${w("tenant")} = refund_stored_value.tenant and x.${w("id")} = (item ->> 'walletId')::uuid for update;`,
    notFound,
    "organization argument",
  )}
  if v_key is not null and exists (select 1 from ${movements} x where x.${m("tenant")} = v_wallet.${w("tenant")} and x.${m("requestKey")} = v_key and x.${m("kind")} = 'refund') then
    return jsonb_build_object('wallet', ${walletJson("v_wallet")}, 'movements', coalesce((
      select jsonb_agg(${movementJson("y")} order by y.${m("slice")}) from ${movements} y
      where y.${m("tenant")} = v_wallet.${w("tenant")} and y.${m("requestKey")} = v_key and y.${m("kind")} = 'refund'), '[]'::jsonb));
  end if;
  if v_want is not null and v_want <= 0 then
    ${invalid("STORED_VALUE_INVALID", "quantity must be a whole number above zero")}
  end if;
  if exists (select 1 from ${lots} x where x.${l("wallet")} = v_wallet.${w("id")} and x.${l("paid")} = 0
      and x.${l("id")} = nullif(item ->> 'lotId', '')::uuid) then
    ${conflict("STORED_VALUE_NOT_REFUNDABLE", "value that was granted free cannot be refunded")}
  end if;
  for v_lot in
    select * from ${lots} x
    where x.${l("wallet")} = v_wallet.${w("id")} and x.${l("status")} = 'active' and x.${l("remaining")} > 0 and x.${l("paid")} > 0
      and (nullif(item ->> 'lotId', '') is null or x.${l("id")} = (item ->> 'lotId')::uuid)
    order by x.${l("expiresAt")} nulls last, x.${l("createdAt")}, x.${l("id")}
    for update
  loop
    v_take := least(v_lot.${l("remaining")}, coalesce(v_want, v_lot.${l("remaining")}));
    v_id := ${fn("value_lot_remove")}(v_lot.${l("id")}, v_take, 'refund', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_want := case when v_want is null then null else v_want - v_take end;
    exit when v_want = 0;
  end loop;
  if v_want is not null and v_want > 0 or cardinality(v_ids) = 0 then
    ${conflict("STORED_VALUE_NOT_REFUNDABLE", "the wallet holds no paid value to refund, or less than the quantity asked for")}
  end if;
  select coalesce(jsonb_agg(${movementJson("y")} order by y.${m("slice")}), '[]'::jsonb) into v_out from ${movements} y where y.${m("id")} = any(v_ids);
  select * into v_wallet from ${wallets} x where x.${w("id")} = v_wallet.${w("id")};
  return jsonb_build_object('wallet', ${walletJson("v_wallet")}, 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    ${invalid("STORED_VALUE_INVALID", "a refund needs a wallet and a quantity above zero")}
end;
$$;
${userGrant(`${fn("refund_stored_value")}(${idType}, jsonb)`)}

-- Gives back what a consume movement took, to the lot it came from. The lot
-- must not have expired or been refunded. Books the release back.
-- @bsb-human-only
create or replace function ${fn("restore_stored_value")}(movement_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old ${movements}%rowtype;
  v_move ${movements}%rowtype;
  v_wallet ${wallets}%rowtype;
  v_lot ${lots}%rowtype;
  v_entry uuid;
begin
  select * into v_old from ${movements} x where x.${m("id")} = restore_stored_value.movement_id;
  if not found or not ${can(`v_old.${m("tenant")}`, redeem)} then
    ${notFound}
  end if;
  select * into v_wallet from ${wallets} x where x.${w("id")} = v_old.${m("wallet")} for update;
  select * into v_lot from ${lots} x where x.${l("id")} = v_old.${m("lot")} for update;
  if v_old.${m("kind")} <> 'consume' then
    ${conflict("STORED_VALUE_NOT_RESTORABLE", "only a consume movement can be restored")}
  end if;
  if exists (select 1 from ${movements} x where x.${m("restores")} = v_old.${m("id")}) then
    ${conflict("STORED_VALUE_NOT_RESTORABLE", "the movement was restored already")}
  end if;
  if v_lot.${l("status")} = 'expired' or v_lot.${l("refunded")} > 0 or v_wallet.${w("status")} <> 'active' then
    ${conflict("STORED_VALUE_NOT_RESTORABLE", "the lot expired or was refunded, or the wallet is closed")}
  end if;
  update ${lots} x set ${l("remaining")} = x.${l("remaining")} + v_old.${m("quantity")}, ${l("released")} = x.${l("released")} - v_old.${m("revenueAmount")},
      ${l("status")} = 'active'
    where x.${l("id")} = v_lot.${l("id")};
  insert into ${movements} (${m("tenant")}, ${m("wallet")}, ${m("lot")}, ${m("kind")}, ${m("quantity")}, ${m("revenueAmount")}, ${m("currency")}, ${m("balanceAfter")}, ${m("referenceType")}, ${m("referenceId")},
    ${m("restores")}, ${m("requestKey")}, ${m("slice")}, ${m("note")}, ${m("actor")})
  values (v_old.${m("tenant")}, v_old.${m("wallet")}, v_old.${m("lot")}, 'restore', v_old.${m("quantity")}, -v_old.${m("revenueAmount")}, v_old.${m("currency")}, 0, v_old.${m("referenceType")}, v_old.${m("referenceId")},
    v_old.${m("id")}, null, 0, nullif(restore_stored_value.note, ''), auth.uid())
  returning * into v_move;
  update ${movements} x set ${m("balanceAfter")} = ${balance(`v_wallet.${w("id")}`)} where x.${m("id")} = v_move.${m("id")} returning * into v_move;
  v_entry := ${post("v_wallet", `v_move.${m("id")}`, `v_old.${m("quantity")}`, "restored")};
  update ${movements} x set ${m("ledgerTransaction")} = v_entry where x.${m("id")} = v_move.${m("id")};
  ${book("stored_value_release", `v_move.${m("id")}`)}
  ${movementRecord("value_movement.restored", "v_move", "v_wallet", "restored stored value")}
  return ${movementJson("v_move")};
end;
$$;
${userGrant(`${fn("restore_stored_value")}(uuid, text)`)}

-- Expires every lot whose expiry has passed (as_of, now by default): what is
-- left of it leaves the wallet, and the paid share of it goes to revenue.
-- Returns the lots it expired. A cron job holds manage.
create or replace function ${fn("expire_stored_value")}(tenant ${idType}, as_of timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot ${lots}%rowtype;
  v_id uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not ${can("expire_stored_value.tenant", manage)} then
    ${forbidden("not allowed to manage stored value")}
  end if;
  for v_lot in
    select * from ${lots} x
    where x.${l("tenant")} = expire_stored_value.tenant and x.${l("status")} = 'active' and x.${l("remaining")} > 0
      and x.${l("expiresAt")} <= coalesce(expire_stored_value.as_of, now())
    order by x.${l("expiresAt")}, x.${l("id")}
    for update skip locked
  loop
    v_id := ${fn("value_lot_remove")}(v_lot.${l("id")}, v_lot.${l("remaining")}, 'expire', null, 0, null, null, null);
    v_out := v_out || jsonb_build_array(jsonb_build_object('lotId', v_lot.${l("id")}, 'walletId', v_lot.${l("wallet")}, 'movementId', v_id, 'quantity', v_lot.${l("remaining")}::text));
  end loop;
  ${hooks("after_stored_value_expire", [idType, "expire_stored_value.tenant"])}
  return v_out;
end;
$$;
${userGrant(`${fn("expire_stored_value")}(${idType}, timestamptz)`)}

-- Closes a wallet: it takes no more value and gives none. Nothing may be left
-- in it, so refund or spend the balance first.
create or replace function ${fn("close_value_wallet")}(wallet_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet ${wallets}%rowtype;
begin${getWallet("close_value_wallet.wallet_id", manage, true)}
  if v_wallet.${w("status")} = 'closed' then
    return ${walletJson("v_wallet")};
  end if;
  if ${balance(`v_wallet.${w("id")}`)} > 0 then
    ${conflict("STORED_VALUE_NOT_EMPTY", "the wallet still holds value")}
  end if;
  update ${wallets} x set ${w("status")} = 'closed', ${w("updatedAt")} = now() where x.${w("id")} = v_wallet.${w("id")} returning * into v_wallet;
  ${walletRecord("value_wallet.closed", "v_wallet", "closed a wallet")}
  return ${walletJson("v_wallet")};
end;
$$;
${userGrant(`${fn("close_value_wallet")}(uuid, text)`)}

create or replace function ${fn("get_value_wallet")}(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet ${wallets}%rowtype;
begin${getWallet("get_value_wallet.wallet_id", read)}
  return ${walletJson("v_wallet")};
end;
$$;
${userGrant(`${fn("get_value_wallet")}(uuid)`)}

-- A gift card by its code, with its balance, for the till or the portal.
-- Spending it needs redeem. An unknown code returns null, whatever the case
-- or the dashes.
create or replace function ${fn("find_gift_card")}(tenant ${idType}, code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet ${wallets}%rowtype;
begin
  if not ${can("find_gift_card.tenant", redeem)} then
    ${forbidden("not allowed to spend stored value")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_wallet from ${wallets} x
    where x.${w("tenant")} = find_gift_card.tenant
      and x.${w("codeHash")} = encode(sha256(convert_to(upper(replace(coalesce(find_gift_card.code, ''), '-', '')), 'utf8')), 'hex');`,
    "return null;",
    "organization argument",
  )}
  return ${walletJson("v_wallet")};
end;
$$;
${userGrant(`${fn("find_gift_card")}(${idType}, text)`)}

-- Wallets, newest first. filters is { kind, unit, status, partyType, partyId
-- (each a value or a list), search, sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749).
create or replace function ${fn("list_value_wallets")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_value_wallets.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(walletList)}
begin
  if not ${can("list_value_wallets.tenant", read)} then
    ${forbidden("not allowed to read stored value")}
  end if;
  ${listBody(walletList)}
end;
$$;
${userGrant(`${fn("list_value_wallets")}(${idType}, jsonb)`)}

create or replace function ${fn("list_value_lots")}(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet ${wallets}%rowtype;
begin${getWallet("list_value_lots.wallet_id", read)}
  return coalesce((select jsonb_agg(${lotJson("y")} order by y.${l("expiresAt")} nulls last, y.${l("createdAt")}, y.${l("id")}) from ${lots} y where y.${l("wallet")} = v_wallet.${w("id")}), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_value_lots")}(uuid)`)}

create or replace function ${fn("list_value_movements")}(wallet_id uuid, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet ${wallets}%rowtype;
begin${getWallet("list_value_movements.wallet_id", read)}
  return coalesce((
    select jsonb_agg(z.item order by z.created_at desc, z.id) from (
      select y.${m("id")} as id, y.${m("createdAt")} as created_at, ${movementJson("y")} as item from ${movements} y
      where y.${m("wallet")} = v_wallet.${w("id")}
      order by y.${m("createdAt")} desc, y.${m("id")}
      limit least(greatest(coalesce(list_value_movements.max_rows, 100), 1), 1000)
    ) z), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_value_movements")}(uuid, integer)`)}

-- What a customer holds: one row per wallet that is not closed, with its
-- balance and the next expiry.
create or replace function ${fn("value_balances")}(tenant ${idType}, party_type text, party_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("value_balances.tenant", read)} then
    ${forbidden("not allowed to read stored value")}
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('walletId', x.${w("id")}, 'kind', x.${w("kind")}, 'unit', x.${w("unit")}, 'balance', ${balance(`x.${w("id")}`)}::text,
      'nextExpiry', (select min(b.${l("expiresAt")}) from ${lots} b where b.${l("wallet")} = x.${w("id")} and b.${l("status")} = 'active' and b.${l("remaining")} > 0 and b.${l("expiresAt")} > now()))
      order by x.${w("kind")}, x.${w("unit")})
    from ${wallets} x
    where x.${w("tenant")} = value_balances.tenant and x.${w("partyType")} = value_balances.party_type and x.${w("partyId")} = value_balances.party_id and x.${w("status")} <> 'closed'
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("value_balances")}(${idType}, text, text)`)}

-- The liability for stored value that was paid for: per currency, what was
-- paid in, what already went to revenue or back to customers, and what is
-- outstanding. Plus the units outstanding per unit, which an expiry will
-- release. It is the balance of deferred revenue that stored value accounts
-- for.
create or replace function ${fn("stored_value_liability")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not ${can("stored_value_liability.tenant", read)} then
    ${forbidden("not allowed to read stored value")}
  end if;
  return jsonb_build_object(
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'paid', z.paid::text, 'released', z.released::text, 'refunded', z.refunded::text,
        'outstanding', (z.paid - z.released - z.refunded)::text) order by z.currency)
      from (
        select x.${l("fundingCurrency")} as currency, sum(x.${l("paid")}) as paid, sum(x.${l("released")}) as released, sum(x.${l("refunded")}) as refunded
        from ${lots} x where x.${l("tenant")} = stored_value_liability.tenant and x.${l("paid")} > 0 group by x.${l("fundingCurrency")}
      ) z), '[]'::jsonb),
    'units', coalesce((
      select jsonb_agg(jsonb_build_object('unit', z.unit, 'outstanding', z.remaining::text) order by z.unit)
      from (
        select y.${w("unit")} as unit, sum(x.${l("remaining")}) as remaining
        from ${lots} x join ${wallets} y on y.${w("id")} = x.${l("wallet")}
        where x.${l("tenant")} = stored_value_liability.tenant and x.${l("status")} = 'active' and x.${l("remaining")} > 0
        group by y.${w("unit")}
      ) z), '[]'::jsonb));
end;
$$;
${userGrant(`${fn("stored_value_liability")}(${idType})`)}
`;
}
