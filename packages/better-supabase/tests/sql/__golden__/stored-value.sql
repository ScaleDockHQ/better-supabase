-- ==== alone: schema supabase/schemas/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block stored-value@1 managed
-- @bsb-hash sha256:687bf5abf894a8f31939071cd8ff2e4ac2a98028f6ebd5a24abb0c8b930111e9
-- Stored value for a tenant's own customers: store credit, prepaid packs of units such as lessons or hours, and gift cards redeemed by code, as lots with an expiry spent earliest expiry first, with balances, refunds, restores, an expiry job, ledger postings for every movement and a deferred revenue liability that releases to revenue as paid value is used or expires.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Stored value for a tenant's own customers: store credit, prepaid packs of
-- units (lessons, hours, visits) and gift cards, as lots with an expiry that
-- are spent earliest expiry first. Every movement posts on the ledger, and
-- value that was paid for is a deferred revenue liability that releases to
-- revenue as it is used or expires.

-- A balance a customer holds: store credit or a gift card in a currency, or a
-- prepaid pack in a currency or a unit such as lesson or hour. Credits and
-- packs belong to a party, one wallet per party, kind and unit. A gift card
-- stands alone: it keeps the hash of its code and the last four characters,
-- never the code. The balance lives in the lots; the ledger mirrors it on
-- one account per wallet.
create table "better_supabase"."value_wallets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "party_type" text,
  "party_id" text,
  "kind" text not null constraint bsb_value_wallets_kind_check check ("kind" in ('credit', 'pack', 'gift_card')),
  -- A currency (EUR, minor units) or, for a pack, a lowercase unit key (lesson).
  "unit" text not null constraint bsb_value_wallets_unit_check check ("unit" ~ '^[A-Z]{3}$' or "unit" ~ '^[a-z][a-z0-9_.-]{0,40}$'),
  "name" text not null constraint bsb_value_wallets_name_check check (length("name") >= 1 and length("name") <= 200),
  "status" text not null default 'active' constraint bsb_value_wallets_status_check check ("status" in ('active', 'closed')),
  "code_hash" text,
  "code_hint" text,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_value_wallets_check check (("party_type" is null) = ("party_id" is null)),
  constraint bsb_value_wallets_check1 check ("kind" = 'gift_card' or "party_type" is not null),
  constraint bsb_value_wallets_check2 check (("kind" = 'gift_card') = ("code_hash" is not null)),
  constraint bsb_value_wallets_check3 check ("kind" = 'pack' or "unit" ~ '^[A-Z]{3}$')
);
create unique index "value_wallets_party_key" on "better_supabase"."value_wallets" ("tenant_id", "kind", "unit", "party_type", "party_id") where "kind" <> 'gift_card';
create unique index "value_wallets_code_key" on "better_supabase"."value_wallets" ("tenant_id", "code_hash") where "code_hash" is not null;
create index "value_wallets_party_idx" on "better_supabase"."value_wallets" ("tenant_id", "party_type", "party_id");
alter table "better_supabase"."value_wallets" enable row level security;
revoke all on "better_supabase"."value_wallets" from public, anon, authenticated;
grant select on "better_supabase"."value_wallets" to authenticated;
grant all on "better_supabase"."value_wallets" to service_role;
create policy bsb_value_wallets_read on "better_supabase"."value_wallets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- One issue of value into a wallet. quantity is minor units for money and
-- whole units for a pack. paid is what the customer paid for it, in
-- funding_currency: it is the liability the lot stands for, and released and
-- refunded add up to it as the lot is used, expires or is refunded. Lots are
-- spent earliest expiry first.
create table "better_supabase"."value_lots" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "wallet_id" uuid not null,
  "quantity" bigint not null constraint bsb_value_lots_quantity_check check ("quantity" > 0),
  "remaining" bigint not null constraint bsb_value_lots_remaining_check check ("remaining" >= 0),
  "paid" bigint not null default 0 constraint bsb_value_lots_paid_check check ("paid" >= 0),
  "funding_currency" char(3) constraint bsb_value_lots_funding_currency_check check ("funding_currency" is null or "funding_currency" ~ '^[A-Z]{3}$'),
  "released" bigint not null default 0 constraint bsb_value_lots_released_check check ("released" >= 0),
  "refunded" bigint not null default 0 constraint bsb_value_lots_refunded_check check ("refunded" >= 0),
  "expires_at" timestamptz,
  "status" text not null default 'active' constraint bsb_value_lots_status_check check ("status" in ('active', 'exhausted', 'expired')),
  "source" text not null default 'grant' constraint bsb_value_lots_source_check check ("source" in ('purchase', 'grant', 'adjustment', 'migration')),
  "reference_type" text constraint bsb_value_lots_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_lots_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "note" text constraint bsb_value_lots_note_check check ("note" is null or length("note") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "wallet_id") references "better_supabase"."value_wallets" ("tenant_id", "id") on delete cascade,
  unique ("tenant_id", "id"),
  constraint bsb_value_lots_check check ("remaining" <= "quantity"),
  constraint bsb_value_lots_check1 check ("paid" = 0 or "funding_currency" is not null),
  constraint bsb_value_lots_check2 check ("released" + "refunded" <= "paid")
);
create index "value_lots_spend_idx" on "better_supabase"."value_lots" ("wallet_id", "expires_at") where "status" = 'active' and "remaining" > 0;
create index "value_lots_wallet_idx" on "better_supabase"."value_lots" ("tenant_id", "wallet_id");
create index "value_lots_expiry_idx" on "better_supabase"."value_lots" ("tenant_id", "expires_at") where "status" = 'active' and "remaining" > 0 and "expires_at" is not null;
alter table "better_supabase"."value_lots" enable row level security;
revoke all on "better_supabase"."value_lots" from public, anon, authenticated;
grant select on "better_supabase"."value_lots" to authenticated;
grant all on "better_supabase"."value_lots" to service_role;
create policy bsb_value_lots_read on "better_supabase"."value_lots"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- The append-only history of a wallet. kind is issue, consume, expire, refund
-- or restore (which undoes a consume). revenue_amount is the paid share that
-- went to revenue (negative on a restore), refund_amount the paid share paid
-- back. request_key and slice make a repeated request return the first
-- result: one request that spans several lots writes one movement per lot.
create table "better_supabase"."value_movements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "wallet_id" uuid not null,
  "lot_id" uuid,
  "kind" text not null constraint bsb_value_movements_kind_check check ("kind" in ('issue', 'consume', 'expire', 'refund', 'restore')),
  "quantity" bigint not null constraint bsb_value_movements_quantity_check check ("quantity" > 0),
  "revenue_amount" bigint not null default 0,
  "refund_amount" bigint not null default 0 constraint bsb_value_movements_refund_amount_check check ("refund_amount" >= 0),
  "currency" char(3),
  "balance_after" bigint not null default 0,
  "reference_type" text constraint bsb_value_movements_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_movements_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "restores_id" uuid,
  "request_key" text constraint bsb_value_movements_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "slice" integer not null default 0,
  "note" text constraint bsb_value_movements_note_check check ("note" is null or length("note") <= 2000),
  "ledger_transaction_id" uuid,
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("tenant_id", "wallet_id") references "better_supabase"."value_wallets" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "lot_id") references "better_supabase"."value_lots" ("tenant_id", "id") on delete cascade,
  foreign key ("restores_id") references "better_supabase"."value_movements" ("id") on delete restrict
);
create unique index "value_movements_request_key" on "better_supabase"."value_movements" ("tenant_id", "kind", "request_key", "slice") where "request_key" is not null;
create unique index "value_movements_restore_key" on "better_supabase"."value_movements" ("restores_id") where "restores_id" is not null;
create index "value_movements_wallet_idx" on "better_supabase"."value_movements" ("tenant_id", "wallet_id", "created_at" desc);
create index "value_movements_lot_idx" on "better_supabase"."value_movements" ("tenant_id", "lot_id") where "lot_id" is not null;
alter table "better_supabase"."value_movements" enable row level security;
revoke all on "better_supabase"."value_movements" from public, anon, authenticated;
grant select on "better_supabase"."value_movements" to authenticated;
grant all on "better_supabase"."value_movements" to service_role;
create policy bsb_value_movements_read on "better_supabase"."value_movements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- Finds or opens the wallet an item names and returns { walletId, code }. A
-- gift card is always opened new, with a random code that only this call can
-- show: the table keeps its hash and its last four characters. Credits and
-- packs belong to a party, one wallet per party, kind and unit. Internal.
create or replace function "better_supabase"."value_wallet_for"(tenant uuid, item jsonb, fields jsonb default null)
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
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_code text;
begin
  if nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."id" = (item ->> 'walletId')::uuid and x."tenant_id" = value_wallet_for.tenant for update;
    if not found then
      raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
    end if;
    return jsonb_build_object('walletId', v_wallet."id", 'code', null);
  end if;
  if v_kind is null or v_kind not in ('credit', 'pack', 'gift_card') or v_unit is null
    or not (v_unit ~ '^[A-Z]{3}$' or (v_kind = 'pack' and v_unit ~ '^[a-z][a-z0-9_.-]{0,40}$')) then
    raise exception 'a wallet is a credit or gift card in a currency (EUR), or a pack in a currency or a unit key (lesson)' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_type is not null and not false then
    raise exception 'the customer is unknown or not in this organization' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' and v_type is null then
    raise exception 'a credit or pack belongs to a customer' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = value_wallet_for.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = v_type and x."party_id" = v_id for update;
    if found then
      return jsonb_build_object('walletId', v_wallet."id", 'code', null);
    end if;
  else
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  end if;
  insert into "better_supabase"."value_wallets" ("tenant_id", "party_type", "party_id", "kind", "unit", "name", "code_hash", "code_hint", "metadata", "created_by")
  values (value_wallet_for.tenant, v_type, v_id, v_kind, v_unit, coalesce(nullif(trim(item ->> 'name'), ''), left(initcap(replace(v_kind, '_', ' ')) || ' ' || v_unit, 200)),
    case when v_code is null then null else encode(sha256(convert_to(v_code, 'utf8')), 'hex') end,
    case when v_code is null then null else right(v_code, 4) end,
    coalesce(item -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_wallet;
  null;
  return jsonb_build_object('walletId', v_wallet."id", 'code', case when v_code is null then null else substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4) end);
end;
$$;
revoke execute on function "better_supabase"."value_wallet_for"(uuid, jsonb, jsonb) from public, anon, authenticated;

-- Takes quantity out of one lot, as a consume, an expiry or a refund, and
-- returns the movement. The paid share of what leaves is the lot's paid
-- amount times the units removed so far over its quantity, rounded down and
-- differenced, so the shares add up to exactly what was paid. Internal.
create or replace function "better_supabase"."value_lot_remove"(lot_id uuid, take bigint, kind text, request_key text, slice integer, reference_type text, reference_id text, note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_before bigint;
  v_portion bigint;
  v_left bigint;
  v_entry uuid;
begin
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = value_lot_remove.lot_id for update;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_lot."wallet_id";
  v_before := v_lot."quantity" - v_lot."remaining";
  v_portion := (floor(v_lot."paid"::numeric * (v_before + value_lot_remove.take) / v_lot."quantity")
    - floor(v_lot."paid"::numeric * v_before / v_lot."quantity"))::bigint;
  v_left := v_lot."remaining" - value_lot_remove.take;
  update "better_supabase"."value_lots" x set "remaining" = v_left,
      "released" = x."released" + case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
      "refunded" = x."refunded" + case when value_lot_remove.kind = 'refund' then v_portion else 0 end,
      "status" = case when v_left > 0 then x."status" when value_lot_remove.kind = 'expire' then 'expired' else 'exhausted' end
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "refund_amount", "currency", "balance_after",
    "reference_type", "reference_id", "request_key", "slice", "note", "actor_id")
  values (v_lot."tenant_id", v_lot."wallet_id", v_lot."id", value_lot_remove.kind, value_lot_remove.take,
    case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
    case when value_lot_remove.kind = 'refund' then v_portion else 0 end, v_lot."funding_currency", 0,
    value_lot_remove.reference_type, value_lot_remove.reference_id, value_lot_remove.request_key, value_lot_remove.slice, value_lot_remove.note, auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_move."wallet_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.removed',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', -value_lot_remove.take),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(-value_lot_remove.take))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  
  if value_lot_remove.kind = 'consume' then
    null;
  elsif value_lot_remove.kind = 'expire' then
    null;
  else
    null;
  end if;
  return v_move."id";
end;
$$;
revoke execute on function "better_supabase"."value_lot_remove"(uuid, bigint, text, text, integer, text, text, text) from public, anon, authenticated;

-- Issues stored value into a wallet: a new lot, with an optional expiry and
-- the money paid for it. item: { walletId } or { partyType, partyId, kind,
-- unit }, or { kind: 'gift_card', unit } for a new card; quantity (minor
-- units for money, whole units for a pack), expiresAt, paid and fundingCurrency
-- (what the customer paid, in minor units, which books to deferred revenue),
-- source (purchase, grant, adjustment, migration), referenceType, referenceId,
-- requestKey (a repeat returns the first result), note, name, metadata. A new
-- gift card's code is in the result once and never again.
-- @bsb-human-only
create or replace function "better_supabase"."issue_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_found jsonb;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_qty bigint := (item ->> 'quantity')::bigint;
  v_paid bigint := coalesce((item ->> 'paid')::bigint, 0);
  v_currency text := upper(nullif(item ->> 'fundingCurrency', ''));
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_key text := nullif(item ->> 'requestKey', '');
  v_source text;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', issue_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_key is not null then
    select x.* into v_move from "better_supabase"."value_movements" x
      where x."tenant_id" = issue_stored_value.tenant and x."request_key" = v_key and x."kind" = 'issue';
    if found then
      select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_move."wallet_id";
      select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_move."lot_id";
      return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', null);
    end if;
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_paid < 0 then
    raise exception 'paid must be zero or more' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_issue"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using issue_stored_value.tenant, v_qty;
    end if;
  end;
  v_found := "better_supabase"."value_wallet_for"(issue_stored_value.tenant, item);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = (v_found ->> 'walletId')::uuid for update;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  if v_paid > 0 and v_currency is null then
    v_currency := case when v_wallet."unit" ~ '^[A-Z]{3}$' then v_wallet."unit" end;
  end if;
  if v_paid > 0 and v_currency is null then
    raise exception 'paid on a pack in units needs fundingCurrency' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_expires is null and v_wallet."kind" = 'gift_card' and 0 > 0 then
    v_expires := now() + make_interval(days => 0);
  end if;
  v_source := coalesce(nullif(item ->> 'source', ''), case when v_paid > 0 then 'purchase' else 'grant' end);
  insert into "better_supabase"."value_lots" ("tenant_id", "wallet_id", "quantity", "remaining", "paid", "funding_currency", "expires_at", "source",
    "reference_type", "reference_id", "note", "created_by")
  values (v_wallet."tenant_id", v_wallet."id", v_qty, v_qty, v_paid, case when v_paid > 0 then v_currency end, v_expires, v_source,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''), auth.uid())
  returning * into v_lot;
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "currency", "balance_after", "reference_type", "reference_id",
    "request_key", "slice", "note", "actor_id")
  values (v_wallet."tenant_id", v_wallet."id", v_lot."id", 'issue', v_qty, v_lot."funding_currency", 0, v_lot."reference_type", v_lot."reference_id",
    v_key, 0, v_lot."note", auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.issued',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_qty),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_qty))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_issue"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_move."id";
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', v_found ->> 'code');
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'stored value needs a quantity above zero, a paid amount of zero or more, valid dates and a valid wallet' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Spends quantity from a wallet, earliest expiry first. item: { walletId } or
-- { code } (a gift card) or { partyType, partyId, kind, unit }; quantity;
-- referenceType and referenceId (the booking or invoice it pays for);
-- requestKey (a repeat returns the first result); note. Fails with
-- STORED_VALUE_INSUFFICIENT when the usable balance is short, and uses
-- nothing then. A lot that is past its expiry is not spent.
-- @bsb-human-only
create or replace function "better_supabase"."consume_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', consume_stored_value.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if nullif(item ->> 'code', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant
        and x."code_hash" = encode(sha256(convert_to(upper(replace(item ->> 'code', '-', '')), 'utf8')), 'hex') for update;
  elsif nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  else
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = item ->> 'partyType' and x."party_id" = item ->> 'partyId' for update;
  end if;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'consume') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'consume'), '[]'::jsonb));
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_consume"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using v_wallet."id", v_qty;
    end if;
  end;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) < v_qty then
    raise exception 'the wallet holds less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_INSUFFICIENT';
  end if;
  v_left := v_qty;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", v_left);
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'consume', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'stored value needs a quantity above zero and valid ids' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Takes unused paid value back. item: { walletId } with lotId (one lot) or
-- without (every lot that was paid for), quantity (default all that remains),
-- requestKey, note. Free value is not refundable. The paid share of what is
-- refunded is returned in refundAmount and books as deferred revenue against
-- bank.
-- @bsb-human-only
create or replace function "better_supabase"."refund_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_want bigint := (item ->> 'quantity')::bigint;
  v_key text := nullif(item ->> 'requestKey', '');
  v_take bigint;
  v_slice integer := 0;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', refund_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."tenant_id" = refund_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'refund') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'refund'), '[]'::jsonb));
  end if;
  if v_want is not null and v_want <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."value_lots" x where x."wallet_id" = v_wallet."id" and x."paid" = 0
      and x."id" = nullif(item ->> 'lotId', '')::uuid) then
    raise exception 'value that was granted free cannot be refunded' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0 and x."paid" > 0
      and (nullif(item ->> 'lotId', '') is null or x."id" = (item ->> 'lotId')::uuid)
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", coalesce(v_want, v_lot."remaining"));
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'refund', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_want := case when v_want is null then null else v_want - v_take end;
    exit when v_want = 0;
  end loop;
  if v_want is not null and v_want > 0 or cardinality(v_ids) = 0 then
    raise exception 'the wallet holds no paid value to refund, or less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a refund needs a wallet and a quantity above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Gives back what a consume movement took, to the lot it came from. The lot
-- must not have expired or been refunded. Books the release back.
-- @bsb-human-only
create or replace function "better_supabase"."restore_stored_value"(movement_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old "better_supabase"."value_movements"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."value_movements" x where x."id" = restore_stored_value.movement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'stored_value.redeem'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_old."wallet_id" for update;
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_old."lot_id" for update;
  if v_old."kind" <> 'consume' then
    raise exception 'only a consume movement can be restored' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if exists (select 1 from "better_supabase"."value_movements" x where x."restores_id" = v_old."id") then
    raise exception 'the movement was restored already' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if v_lot."status" = 'expired' or v_lot."refunded" > 0 or v_wallet."status" <> 'active' then
    raise exception 'the lot expired or was refunded, or the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  update "better_supabase"."value_lots" x set "remaining" = x."remaining" + v_old."quantity", "released" = x."released" - v_old."revenue_amount",
      "status" = 'active'
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "currency", "balance_after", "reference_type", "reference_id",
    "restores_id", "request_key", "slice", "note", "actor_id")
  values (v_old."tenant_id", v_old."wallet_id", v_old."lot_id", 'restore', v_old."quantity", -v_old."revenue_amount", v_old."currency", 0, v_old."reference_type", v_old."reference_id",
    v_old."id", null, 0, nullif(restore_stored_value.note, ''), auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.restored',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_old."quantity"),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_old."quantity"))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  return jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at");
end;
$$;
revoke execute on function "better_supabase"."restore_stored_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."restore_stored_value"(uuid, text) to authenticated, service_role;

-- Expires every lot whose expiry has passed (as_of, now by default): what is
-- left of it leaves the wallet, and the paid share of it goes to revenue.
-- Returns the lots it expired. A cron job holds manage.
create or replace function "better_supabase"."expire_stored_value"(tenant uuid, as_of timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_id uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', expire_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."tenant_id" = expire_stored_value.tenant and x."status" = 'active' and x."remaining" > 0
      and x."expires_at" <= coalesce(expire_stored_value.as_of, now())
    order by x."expires_at", x."id"
    for update skip locked
  loop
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_lot."remaining", 'expire', null, 0, null, null, null);
    v_out := v_out || jsonb_build_array(jsonb_build_object('lotId', v_lot."id", 'walletId', v_lot."wallet_id", 'movementId', v_id, 'quantity', v_lot."remaining"::text));
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_expire"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using expire_stored_value.tenant;
    end if;
  end;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) to authenticated, service_role;

-- Closes a wallet: it takes no more value and gives none. Nothing may be left
-- in it, so refund or spend the balance first.
create or replace function "better_supabase"."close_value_wallet"(wallet_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = close_value_wallet.wallet_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.manage'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_wallet."status" = 'closed' then
    return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
  end if;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) > 0 then
    raise exception 'the wallet still holds value' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_EMPTY';
  end if;
  update "better_supabase"."value_wallets" x set "status" = 'closed', "updated_at" = now() where x."id" = v_wallet."id" returning * into v_wallet;
  null;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_value_wallet"(uuid, text) from public, anon;
grant execute on function "better_supabase"."close_value_wallet"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_value_wallet"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = get_value_wallet.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_value_wallet"(uuid) from public, anon;
grant execute on function "better_supabase"."get_value_wallet"(uuid) to authenticated, service_role;

-- A gift card by its code, with its balance, for the till or the portal.
-- Spending it needs redeem. An unknown code returns null, whatever the case
-- or the dashes.
create or replace function "better_supabase"."find_gift_card"(tenant uuid, code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', find_gift_card.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."tenant_id" = find_gift_card.tenant
      and x."code_hash" = encode(sha256(convert_to(upper(replace(coalesce(find_gift_card.code, ''), '-', '')), 'utf8')), 'hex');
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."find_gift_card"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_gift_card"(uuid, text) to authenticated, service_role;

-- Wallets, newest first. filters is { kind, unit, status, partyType, partyId
-- (each a value or a list), search, sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_value_wallets"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_value_wallets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_value_wallets.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind', 'unit', 'status') then
      raise exception 'facet is one of kind, unit, status' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text when 'unit' then (x."unit")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_value_lots"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_lots.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'quantity', y."quantity"::text,
      'remaining', y."remaining"::text, 'paid', y."paid"::text, 'fundingCurrency', y."funding_currency", 'released', y."released"::text,
      'refunded', y."refunded"::text, 'expiresAt', y."expires_at", 'status', y."status", 'source', y."source",
      'referenceType', y."reference_type", 'referenceId', y."reference_id", 'note', y."note", 'createdAt', y."created_at") order by y."expires_at" nulls last, y."created_at", y."id") from "better_supabase"."value_lots" y where y."wallet_id" = v_wallet."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_lots"(uuid) from public, anon;
grant execute on function "better_supabase"."list_value_lots"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_value_movements"(wallet_id uuid, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_movements.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.created_at desc, z.id) from (
      select y."id" as id, y."created_at" as created_at, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") as item from "better_supabase"."value_movements" y
      where y."wallet_id" = v_wallet."id"
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_value_movements.max_rows, 100), 1), 1000)
    ) z), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_movements"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_value_movements"(uuid, integer) to authenticated, service_role;

-- What a customer holds: one row per wallet that is not closed, with its
-- balance and the next expiry.
create or replace function "better_supabase"."value_balances"(tenant uuid, party_type text, party_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', value_balances.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('walletId', x."id", 'kind', x."kind", 'unit', x."unit", 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text,
      'nextExpiry', (select min(b."expires_at") from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and b."remaining" > 0 and b."expires_at" > now()))
      order by x."kind", x."unit")
    from "better_supabase"."value_wallets" x
    where x."tenant_id" = value_balances.tenant and x."party_type" = value_balances.party_type and x."party_id" = value_balances.party_id and x."status" <> 'closed'
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."value_balances"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."value_balances"(uuid, text, text) to authenticated, service_role;

-- The liability for stored value that was paid for: per currency, what was
-- paid in, what already went to revenue or back to customers, and what is
-- outstanding. Plus the units outstanding per unit, which an expiry will
-- release. It is the balance of deferred revenue that stored value accounts
-- for.
create or replace function "better_supabase"."stored_value_liability"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', stored_value_liability.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return jsonb_build_object(
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'paid', z.paid::text, 'released', z.released::text, 'refunded', z.refunded::text,
        'outstanding', (z.paid - z.released - z.refunded)::text) order by z.currency)
      from (
        select x."funding_currency" as currency, sum(x."paid") as paid, sum(x."released") as released, sum(x."refunded") as refunded
        from "better_supabase"."value_lots" x where x."tenant_id" = stored_value_liability.tenant and x."paid" > 0 group by x."funding_currency"
      ) z), '[]'::jsonb),
    'units', coalesce((
      select jsonb_agg(jsonb_build_object('unit', z.unit, 'outstanding', z.remaining::text) order by z.unit)
      from (
        select y."unit" as unit, sum(x."remaining") as remaining
        from "better_supabase"."value_lots" x join "better_supabase"."value_wallets" y on y."id" = x."wallet_id"
        where x."tenant_id" = stored_value_liability.tenant and x."status" = 'active' and x."remaining" > 0
        group by y."unit"
      ) z), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."stored_value_liability"(uuid) from public, anon;
grant execute on function "better_supabase"."stored_value_liability"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."value_wallets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_wallets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_wallets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_wallets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_lots" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_lots" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_lots" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_lots" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_movements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_movements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_movements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_movements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."value_wallets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block-data stored-value
-- @bsb-hash sha256:23400a55930bbff0caf06b7caf294847a2b71d7db60aa63b4fb7e55ba32471aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('stored-value', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block stored-value@1 managed
-- @bsb-hash sha256:84980e2700a0b28008e0b2ac897cb660ca92087949d095433f0ac144493dd6ce
-- Stored value for a tenant's own customers: store credit, prepaid packs of units such as lessons or hours, and gift cards redeemed by code, as lots with an expiry spent earliest expiry first, with balances, refunds, restores, an expiry job, ledger postings for every movement and a deferred revenue liability that releases to revenue as paid value is used or expires.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Stored value for a tenant's own customers: store credit, prepaid packs of
-- units (lessons, hours, visits) and gift cards, as lots with an expiry that
-- are spent earliest expiry first. Every movement posts on the ledger, and
-- value that was paid for is a deferred revenue liability that releases to
-- revenue as it is used or expires.

-- A balance a customer holds: store credit or a gift card in a currency, or a
-- prepaid pack in a currency or a unit such as lesson or hour. Credits and
-- packs belong to a party, one wallet per party, kind and unit. A gift card
-- stands alone: it keeps the hash of its code and the last four characters,
-- never the code. The balance lives in the lots; the ledger mirrors it on
-- one account per wallet.
create table "better_supabase"."value_wallets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "party_type" text,
  "party_id" text,
  "kind" text not null constraint bsb_value_wallets_kind_check check ("kind" in ('credit', 'pack', 'gift_card')),
  -- A currency (EUR, minor units) or, for a pack, a lowercase unit key (lesson).
  "unit" text not null constraint bsb_value_wallets_unit_check check ("unit" ~ '^[A-Z]{3}$' or "unit" ~ '^[a-z][a-z0-9_.-]{0,40}$'),
  "name" text not null constraint bsb_value_wallets_name_check check (length("name") >= 1 and length("name") <= 200),
  "status" text not null default 'active' constraint bsb_value_wallets_status_check check ("status" in ('active', 'closed')),
  "code_hash" text,
  "code_hint" text,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_value_wallets_check check (("party_type" is null) = ("party_id" is null)),
  constraint bsb_value_wallets_check1 check ("kind" = 'gift_card' or "party_type" is not null),
  constraint bsb_value_wallets_check2 check (("kind" = 'gift_card') = ("code_hash" is not null)),
  constraint bsb_value_wallets_check3 check ("kind" = 'pack' or "unit" ~ '^[A-Z]{3}$')
);
create unique index "value_wallets_party_key" on "better_supabase"."value_wallets" ("tenant_id", "kind", "unit", "party_type", "party_id") where "kind" <> 'gift_card';
create unique index "value_wallets_code_key" on "better_supabase"."value_wallets" ("tenant_id", "code_hash") where "code_hash" is not null;
create index "value_wallets_party_idx" on "better_supabase"."value_wallets" ("tenant_id", "party_type", "party_id");
alter table "better_supabase"."value_wallets" enable row level security;
revoke all on "better_supabase"."value_wallets" from public, anon, authenticated;
grant select on "better_supabase"."value_wallets" to authenticated;
grant all on "better_supabase"."value_wallets" to service_role;
create policy bsb_value_wallets_read on "better_supabase"."value_wallets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- One issue of value into a wallet. quantity is minor units for money and
-- whole units for a pack. paid is what the customer paid for it, in
-- funding_currency: it is the liability the lot stands for, and released and
-- refunded add up to it as the lot is used, expires or is refunded. Lots are
-- spent earliest expiry first.
create table "better_supabase"."value_lots" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "wallet_id" uuid not null,
  "quantity" bigint not null constraint bsb_value_lots_quantity_check check ("quantity" > 0),
  "remaining" bigint not null constraint bsb_value_lots_remaining_check check ("remaining" >= 0),
  "paid" bigint not null default 0 constraint bsb_value_lots_paid_check check ("paid" >= 0),
  "funding_currency" char(3) constraint bsb_value_lots_funding_currency_check check ("funding_currency" is null or "funding_currency" ~ '^[A-Z]{3}$'),
  "released" bigint not null default 0 constraint bsb_value_lots_released_check check ("released" >= 0),
  "refunded" bigint not null default 0 constraint bsb_value_lots_refunded_check check ("refunded" >= 0),
  "expires_at" timestamptz,
  "status" text not null default 'active' constraint bsb_value_lots_status_check check ("status" in ('active', 'exhausted', 'expired')),
  "source" text not null default 'grant' constraint bsb_value_lots_source_check check ("source" in ('purchase', 'grant', 'adjustment', 'migration')),
  "reference_type" text constraint bsb_value_lots_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_lots_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "note" text constraint bsb_value_lots_note_check check ("note" is null or length("note") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "wallet_id") references "better_supabase"."value_wallets" ("tenant_id", "id") on delete cascade,
  unique ("tenant_id", "id"),
  constraint bsb_value_lots_check check ("remaining" <= "quantity"),
  constraint bsb_value_lots_check1 check ("paid" = 0 or "funding_currency" is not null),
  constraint bsb_value_lots_check2 check ("released" + "refunded" <= "paid")
);
create index "value_lots_spend_idx" on "better_supabase"."value_lots" ("wallet_id", "expires_at") where "status" = 'active' and "remaining" > 0;
create index "value_lots_wallet_idx" on "better_supabase"."value_lots" ("tenant_id", "wallet_id");
create index "value_lots_expiry_idx" on "better_supabase"."value_lots" ("tenant_id", "expires_at") where "status" = 'active' and "remaining" > 0 and "expires_at" is not null;
alter table "better_supabase"."value_lots" enable row level security;
revoke all on "better_supabase"."value_lots" from public, anon, authenticated;
grant select on "better_supabase"."value_lots" to authenticated;
grant all on "better_supabase"."value_lots" to service_role;
create policy bsb_value_lots_read on "better_supabase"."value_lots"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- The append-only history of a wallet. kind is issue, consume, expire, refund
-- or restore (which undoes a consume). revenue_amount is the paid share that
-- went to revenue (negative on a restore), refund_amount the paid share paid
-- back. request_key and slice make a repeated request return the first
-- result: one request that spans several lots writes one movement per lot.
create table "better_supabase"."value_movements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "wallet_id" uuid not null,
  "lot_id" uuid,
  "kind" text not null constraint bsb_value_movements_kind_check check ("kind" in ('issue', 'consume', 'expire', 'refund', 'restore')),
  "quantity" bigint not null constraint bsb_value_movements_quantity_check check ("quantity" > 0),
  "revenue_amount" bigint not null default 0,
  "refund_amount" bigint not null default 0 constraint bsb_value_movements_refund_amount_check check ("refund_amount" >= 0),
  "currency" char(3),
  "balance_after" bigint not null default 0,
  "reference_type" text constraint bsb_value_movements_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_movements_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "restores_id" uuid,
  "request_key" text constraint bsb_value_movements_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "slice" integer not null default 0,
  "note" text constraint bsb_value_movements_note_check check ("note" is null or length("note") <= 2000),
  "ledger_transaction_id" uuid,
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("tenant_id", "wallet_id") references "better_supabase"."value_wallets" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "lot_id") references "better_supabase"."value_lots" ("tenant_id", "id") on delete cascade,
  foreign key ("restores_id") references "better_supabase"."value_movements" ("id") on delete restrict
);
create unique index "value_movements_request_key" on "better_supabase"."value_movements" ("tenant_id", "kind", "request_key", "slice") where "request_key" is not null;
create unique index "value_movements_restore_key" on "better_supabase"."value_movements" ("restores_id") where "restores_id" is not null;
create index "value_movements_wallet_idx" on "better_supabase"."value_movements" ("tenant_id", "wallet_id", "created_at" desc);
create index "value_movements_lot_idx" on "better_supabase"."value_movements" ("tenant_id", "lot_id") where "lot_id" is not null;
alter table "better_supabase"."value_movements" enable row level security;
revoke all on "better_supabase"."value_movements" from public, anon, authenticated;
grant select on "better_supabase"."value_movements" to authenticated;
grant all on "better_supabase"."value_movements" to service_role;
create policy bsb_value_movements_read on "better_supabase"."value_movements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- Finds or opens the wallet an item names and returns { walletId, code }. A
-- gift card is always opened new, with a random code that only this call can
-- show: the table keeps its hash and its last four characters. Credits and
-- packs belong to a party, one wallet per party, kind and unit. Internal.
create or replace function "better_supabase"."value_wallet_for"(tenant uuid, item jsonb, fields jsonb default null)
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
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_code text;
begin
  if nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."id" = (item ->> 'walletId')::uuid and x."tenant_id" = value_wallet_for.tenant for update;
    if not found then
      raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
    end if;
    return jsonb_build_object('walletId', v_wallet."id", 'code', null);
  end if;
  if v_kind is null or v_kind not in ('credit', 'pack', 'gift_card') or v_unit is null
    or not (v_unit ~ '^[A-Z]{3}$' or (v_kind = 'pack' and v_unit ~ '^[a-z][a-z0-9_.-]{0,40}$')) then
    raise exception 'a wallet is a credit or gift card in a currency (EUR), or a pack in a currency or a unit key (lesson)' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_type is not null and not false then
    raise exception 'the customer is unknown or not in this organization' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' and v_type is null then
    raise exception 'a credit or pack belongs to a customer' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = value_wallet_for.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = v_type and x."party_id" = v_id for update;
    if found then
      return jsonb_build_object('walletId', v_wallet."id", 'code', null);
    end if;
  else
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  end if;
  insert into "better_supabase"."value_wallets" ("tenant_id", "party_type", "party_id", "kind", "unit", "name", "code_hash", "code_hint", "metadata", "created_by")
  values (value_wallet_for.tenant, v_type, v_id, v_kind, v_unit, coalesce(nullif(trim(item ->> 'name'), ''), left(initcap(replace(v_kind, '_', ' ')) || ' ' || v_unit, 200)),
    case when v_code is null then null else encode(sha256(convert_to(v_code, 'utf8')), 'hex') end,
    case when v_code is null then null else right(v_code, 4) end,
    coalesce(item -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_wallet;
  perform "better_supabase".emit_event(
    'value_wallet.opened',
    jsonb_build_object('organizationId', v_wallet."tenant_id", 'id', v_wallet."id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id", 'kind', v_wallet."kind", 'unit', v_wallet."unit", 'status', v_wallet."status"),
    'value-wallets/' || v_wallet."id"::text,
    (v_wallet."tenant_id")::text,
    null,
    'better-supabase/stored-value'
  );
  perform better_supabase.audit_event(
    event_type => 'value_wallet.opened',
    category => 'billing',
    target_type => 'value_wallet',
    record_id => v_wallet."id"::text,
    target_label => v_wallet."name",
    summary => 'opened a wallet',
    tenant => (v_wallet."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_wallet."tenant_id", 'id', v_wallet."id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id", 'kind', v_wallet."kind", 'unit', v_wallet."unit", 'status', v_wallet."status")
  );
  return jsonb_build_object('walletId', v_wallet."id", 'code', case when v_code is null then null else substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4) end);
end;
$$;
revoke execute on function "better_supabase"."value_wallet_for"(uuid, jsonb, jsonb) from public, anon, authenticated;

-- Takes quantity out of one lot, as a consume, an expiry or a refund, and
-- returns the movement. The paid share of what leaves is the lot's paid
-- amount times the units removed so far over its quantity, rounded down and
-- differenced, so the shares add up to exactly what was paid. Internal.
create or replace function "better_supabase"."value_lot_remove"(lot_id uuid, take bigint, kind text, request_key text, slice integer, reference_type text, reference_id text, note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_before bigint;
  v_portion bigint;
  v_left bigint;
  v_entry uuid;
begin
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = value_lot_remove.lot_id for update;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_lot."wallet_id";
  v_before := v_lot."quantity" - v_lot."remaining";
  v_portion := (floor(v_lot."paid"::numeric * (v_before + value_lot_remove.take) / v_lot."quantity")
    - floor(v_lot."paid"::numeric * v_before / v_lot."quantity"))::bigint;
  v_left := v_lot."remaining" - value_lot_remove.take;
  update "better_supabase"."value_lots" x set "remaining" = v_left,
      "released" = x."released" + case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
      "refunded" = x."refunded" + case when value_lot_remove.kind = 'refund' then v_portion else 0 end,
      "status" = case when v_left > 0 then x."status" when value_lot_remove.kind = 'expire' then 'expired' else 'exhausted' end
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "refund_amount", "currency", "balance_after",
    "reference_type", "reference_id", "request_key", "slice", "note", "actor_id")
  values (v_lot."tenant_id", v_lot."wallet_id", v_lot."id", value_lot_remove.kind, value_lot_remove.take,
    case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
    case when value_lot_remove.kind = 'refund' then v_portion else 0 end, v_lot."funding_currency", 0,
    value_lot_remove.reference_type, value_lot_remove.reference_id, value_lot_remove.request_key, value_lot_remove.slice, value_lot_remove.note, auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_move."wallet_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.removed',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', -value_lot_remove.take),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(-value_lot_remove.take))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('stored_value_release', v_move."id"::text);
  end if;
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('stored_value_refund', v_move."id"::text);
  end if;
  if value_lot_remove.kind = 'consume' then
    perform "better_supabase".emit_event(
    'value_movement.consumed',
    jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id"),
    'value-wallets/' || v_move."wallet_id"::text,
    (v_move."tenant_id")::text,
    null,
    'better-supabase/stored-value'
  );
  perform better_supabase.audit_event(
    event_type => 'value_movement.consumed',
    category => 'billing',
    target_type => 'value_wallet',
    record_id => v_move."wallet_id"::text,
    target_label => v_wallet."name",
    summary => 'used stored value',
    tenant => (v_move."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id")
  );
  elsif value_lot_remove.kind = 'expire' then
    perform "better_supabase".emit_event(
    'value_movement.expired',
    jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id"),
    'value-wallets/' || v_move."wallet_id"::text,
    (v_move."tenant_id")::text,
    null,
    'better-supabase/stored-value'
  );
  perform better_supabase.audit_event(
    event_type => 'value_movement.expired',
    category => 'billing',
    target_type => 'value_wallet',
    record_id => v_move."wallet_id"::text,
    target_label => v_wallet."name",
    summary => 'expired stored value',
    tenant => (v_move."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id")
  );
  else
    perform "better_supabase".emit_event(
    'value_movement.refunded',
    jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id"),
    'value-wallets/' || v_move."wallet_id"::text,
    (v_move."tenant_id")::text,
    null,
    'better-supabase/stored-value'
  );
  perform better_supabase.audit_event(
    event_type => 'value_movement.refunded',
    category => 'billing',
    target_type => 'value_wallet',
    record_id => v_move."wallet_id"::text,
    target_label => v_wallet."name",
    summary => 'refunded stored value',
    tenant => (v_move."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id")
  );
  end if;
  return v_move."id";
end;
$$;
revoke execute on function "better_supabase"."value_lot_remove"(uuid, bigint, text, text, integer, text, text, text) from public, anon, authenticated;

-- Issues stored value into a wallet: a new lot, with an optional expiry and
-- the money paid for it. item: { walletId } or { partyType, partyId, kind,
-- unit }, or { kind: 'gift_card', unit } for a new card; quantity (minor
-- units for money, whole units for a pack), expiresAt, paid and fundingCurrency
-- (what the customer paid, in minor units, which books to deferred revenue),
-- source (purchase, grant, adjustment, migration), referenceType, referenceId,
-- requestKey (a repeat returns the first result), note, name, metadata. A new
-- gift card's code is in the result once and never again.
-- @bsb-human-only
create or replace function "better_supabase"."issue_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_found jsonb;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_qty bigint := (item ->> 'quantity')::bigint;
  v_paid bigint := coalesce((item ->> 'paid')::bigint, 0);
  v_currency text := upper(nullif(item ->> 'fundingCurrency', ''));
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_key text := nullif(item ->> 'requestKey', '');
  v_source text;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', issue_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_key is not null then
    select x.* into v_move from "better_supabase"."value_movements" x
      where x."tenant_id" = issue_stored_value.tenant and x."request_key" = v_key and x."kind" = 'issue';
    if found then
      select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_move."wallet_id";
      select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_move."lot_id";
      return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', null);
    end if;
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_paid < 0 then
    raise exception 'paid must be zero or more' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_issue"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using issue_stored_value.tenant, v_qty;
    end if;
  end;
  v_found := "better_supabase"."value_wallet_for"(issue_stored_value.tenant, item);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = (v_found ->> 'walletId')::uuid for update;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  if v_paid > 0 and v_currency is null then
    v_currency := case when v_wallet."unit" ~ '^[A-Z]{3}$' then v_wallet."unit" end;
  end if;
  if v_paid > 0 and v_currency is null then
    raise exception 'paid on a pack in units needs fundingCurrency' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_expires is null and v_wallet."kind" = 'gift_card' and 0 > 0 then
    v_expires := now() + make_interval(days => 0);
  end if;
  v_source := coalesce(nullif(item ->> 'source', ''), case when v_paid > 0 then 'purchase' else 'grant' end);
  insert into "better_supabase"."value_lots" ("tenant_id", "wallet_id", "quantity", "remaining", "paid", "funding_currency", "expires_at", "source",
    "reference_type", "reference_id", "note", "created_by")
  values (v_wallet."tenant_id", v_wallet."id", v_qty, v_qty, v_paid, case when v_paid > 0 then v_currency end, v_expires, v_source,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''), auth.uid())
  returning * into v_lot;
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "currency", "balance_after", "reference_type", "reference_id",
    "request_key", "slice", "note", "actor_id")
  values (v_wallet."tenant_id", v_wallet."id", v_lot."id", 'issue', v_qty, v_lot."funding_currency", 0, v_lot."reference_type", v_lot."reference_id",
    v_key, 0, v_lot."note", auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.issued',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_qty),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_qty))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('stored_value_issue', v_move."id"::text);
  end if;
  perform "better_supabase".emit_event(
    'value_movement.issued',
    jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id"),
    'value-wallets/' || v_move."wallet_id"::text,
    (v_move."tenant_id")::text,
    null,
    'better-supabase/stored-value'
  );
  perform better_supabase.audit_event(
    event_type => 'value_movement.issued',
    category => 'billing',
    target_type => 'value_wallet',
    record_id => v_move."wallet_id"::text,
    target_label => v_wallet."name",
    summary => 'issued stored value',
    tenant => (v_move."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_issue"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_move."id";
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', v_found ->> 'code');
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'stored value needs a quantity above zero, a paid amount of zero or more, valid dates and a valid wallet' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Spends quantity from a wallet, earliest expiry first. item: { walletId } or
-- { code } (a gift card) or { partyType, partyId, kind, unit }; quantity;
-- referenceType and referenceId (the booking or invoice it pays for);
-- requestKey (a repeat returns the first result); note. Fails with
-- STORED_VALUE_INSUFFICIENT when the usable balance is short, and uses
-- nothing then. A lot that is past its expiry is not spent.
-- @bsb-human-only
create or replace function "better_supabase"."consume_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', consume_stored_value.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if nullif(item ->> 'code', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant
        and x."code_hash" = encode(sha256(convert_to(upper(replace(item ->> 'code', '-', '')), 'utf8')), 'hex') for update;
  elsif nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  else
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = item ->> 'partyType' and x."party_id" = item ->> 'partyId' for update;
  end if;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'consume') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'consume'), '[]'::jsonb));
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_consume"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using v_wallet."id", v_qty;
    end if;
  end;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) < v_qty then
    raise exception 'the wallet holds less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_INSUFFICIENT';
  end if;
  v_left := v_qty;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", v_left);
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'consume', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'stored value needs a quantity above zero and valid ids' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Takes unused paid value back. item: { walletId } with lotId (one lot) or
-- without (every lot that was paid for), quantity (default all that remains),
-- requestKey, note. Free value is not refundable. The paid share of what is
-- refunded is returned in refundAmount and books as deferred revenue against
-- bank.
-- @bsb-human-only
create or replace function "better_supabase"."refund_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_want bigint := (item ->> 'quantity')::bigint;
  v_key text := nullif(item ->> 'requestKey', '');
  v_take bigint;
  v_slice integer := 0;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', refund_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."tenant_id" = refund_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'refund') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'refund'), '[]'::jsonb));
  end if;
  if v_want is not null and v_want <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."value_lots" x where x."wallet_id" = v_wallet."id" and x."paid" = 0
      and x."id" = nullif(item ->> 'lotId', '')::uuid) then
    raise exception 'value that was granted free cannot be refunded' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0 and x."paid" > 0
      and (nullif(item ->> 'lotId', '') is null or x."id" = (item ->> 'lotId')::uuid)
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", coalesce(v_want, v_lot."remaining"));
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'refund', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_want := case when v_want is null then null else v_want - v_take end;
    exit when v_want = 0;
  end loop;
  if v_want is not null and v_want > 0 or cardinality(v_ids) = 0 then
    raise exception 'the wallet holds no paid value to refund, or less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a refund needs a wallet and a quantity above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Gives back what a consume movement took, to the lot it came from. The lot
-- must not have expired or been refunded. Books the release back.
-- @bsb-human-only
create or replace function "better_supabase"."restore_stored_value"(movement_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old "better_supabase"."value_movements"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."value_movements" x where x."id" = restore_stored_value.movement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'stored_value.redeem'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_old."wallet_id" for update;
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_old."lot_id" for update;
  if v_old."kind" <> 'consume' then
    raise exception 'only a consume movement can be restored' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if exists (select 1 from "better_supabase"."value_movements" x where x."restores_id" = v_old."id") then
    raise exception 'the movement was restored already' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if v_lot."status" = 'expired' or v_lot."refunded" > 0 or v_wallet."status" <> 'active' then
    raise exception 'the lot expired or was refunded, or the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  update "better_supabase"."value_lots" x set "remaining" = x."remaining" + v_old."quantity", "released" = x."released" - v_old."revenue_amount",
      "status" = 'active'
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "currency", "balance_after", "reference_type", "reference_id",
    "restores_id", "request_key", "slice", "note", "actor_id")
  values (v_old."tenant_id", v_old."wallet_id", v_old."lot_id", 'restore', v_old."quantity", -v_old."revenue_amount", v_old."currency", 0, v_old."reference_type", v_old."reference_id",
    v_old."id", null, 0, nullif(restore_stored_value.note, ''), auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.restored',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_old."quantity"),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_old."quantity"))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  if not better_supabase.import_run() is not null then
    perform "better_supabase"."accounting_post_source"('stored_value_release', v_move."id"::text);
  end if;
  perform "better_supabase".emit_event(
    'value_movement.restored',
    jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id"),
    'value-wallets/' || v_move."wallet_id"::text,
    (v_move."tenant_id")::text,
    null,
    'better-supabase/stored-value'
  );
  perform better_supabase.audit_event(
    event_type => 'value_movement.restored',
    category => 'billing',
    target_type => 'value_wallet',
    record_id => v_move."wallet_id"::text,
    target_label => v_wallet."name",
    summary => 'restored stored value',
    tenant => (v_move."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_move."tenant_id", 'id', v_move."id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
        'quantity', v_move."quantity"::text, 'unit', v_wallet."unit", 'balance', v_move."balance_after"::text, 'revenueAmount', v_move."revenue_amount"::text,
        'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency", 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id")
  );
  return jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at");
end;
$$;
revoke execute on function "better_supabase"."restore_stored_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."restore_stored_value"(uuid, text) to authenticated, service_role;

-- Expires every lot whose expiry has passed (as_of, now by default): what is
-- left of it leaves the wallet, and the paid share of it goes to revenue.
-- Returns the lots it expired. A cron job holds manage.
create or replace function "better_supabase"."expire_stored_value"(tenant uuid, as_of timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_id uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', expire_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."tenant_id" = expire_stored_value.tenant and x."status" = 'active' and x."remaining" > 0
      and x."expires_at" <= coalesce(expire_stored_value.as_of, now())
    order by x."expires_at", x."id"
    for update skip locked
  loop
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_lot."remaining", 'expire', null, 0, null, null, null);
    v_out := v_out || jsonb_build_array(jsonb_build_object('lotId', v_lot."id", 'walletId', v_lot."wallet_id", 'movementId', v_id, 'quantity', v_lot."remaining"::text));
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_expire"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using expire_stored_value.tenant;
    end if;
  end;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) to authenticated, service_role;

-- Closes a wallet: it takes no more value and gives none. Nothing may be left
-- in it, so refund or spend the balance first.
create or replace function "better_supabase"."close_value_wallet"(wallet_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = close_value_wallet.wallet_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.manage'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_wallet."status" = 'closed' then
    return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
  end if;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) > 0 then
    raise exception 'the wallet still holds value' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_EMPTY';
  end if;
  update "better_supabase"."value_wallets" x set "status" = 'closed', "updated_at" = now() where x."id" = v_wallet."id" returning * into v_wallet;
  perform "better_supabase".emit_event(
    'value_wallet.closed',
    jsonb_build_object('organizationId', v_wallet."tenant_id", 'id', v_wallet."id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id", 'kind', v_wallet."kind", 'unit', v_wallet."unit", 'status', v_wallet."status"),
    'value-wallets/' || v_wallet."id"::text,
    (v_wallet."tenant_id")::text,
    null,
    'better-supabase/stored-value'
  );
  perform better_supabase.audit_event(
    event_type => 'value_wallet.closed',
    category => 'billing',
    target_type => 'value_wallet',
    record_id => v_wallet."id"::text,
    target_label => v_wallet."name",
    summary => 'closed a wallet',
    tenant => (v_wallet."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_wallet."tenant_id", 'id', v_wallet."id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id", 'kind', v_wallet."kind", 'unit', v_wallet."unit", 'status', v_wallet."status")
  );
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_value_wallet"(uuid, text) from public, anon;
grant execute on function "better_supabase"."close_value_wallet"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_value_wallet"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = get_value_wallet.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_value_wallet"(uuid) from public, anon;
grant execute on function "better_supabase"."get_value_wallet"(uuid) to authenticated, service_role;

-- A gift card by its code, with its balance, for the till or the portal.
-- Spending it needs redeem. An unknown code returns null, whatever the case
-- or the dashes.
create or replace function "better_supabase"."find_gift_card"(tenant uuid, code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', find_gift_card.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."tenant_id" = find_gift_card.tenant
      and x."code_hash" = encode(sha256(convert_to(upper(replace(coalesce(find_gift_card.code, ''), '-', '')), 'utf8')), 'hex');
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."find_gift_card"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_gift_card"(uuid, text) to authenticated, service_role;

-- Wallets, newest first. filters is { kind, unit, status, partyType, partyId
-- (each a value or a list), search, sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_value_wallets"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_value_wallets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_value_wallets.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind', 'unit', 'status') then
      raise exception 'facet is one of kind, unit, status' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text when 'unit' then (x."unit")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_value_lots"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_lots.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'quantity', y."quantity"::text,
      'remaining', y."remaining"::text, 'paid', y."paid"::text, 'fundingCurrency', y."funding_currency", 'released', y."released"::text,
      'refunded', y."refunded"::text, 'expiresAt', y."expires_at", 'status', y."status", 'source', y."source",
      'referenceType', y."reference_type", 'referenceId', y."reference_id", 'note', y."note", 'createdAt', y."created_at") order by y."expires_at" nulls last, y."created_at", y."id") from "better_supabase"."value_lots" y where y."wallet_id" = v_wallet."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_lots"(uuid) from public, anon;
grant execute on function "better_supabase"."list_value_lots"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_value_movements"(wallet_id uuid, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_movements.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.created_at desc, z.id) from (
      select y."id" as id, y."created_at" as created_at, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") as item from "better_supabase"."value_movements" y
      where y."wallet_id" = v_wallet."id"
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_value_movements.max_rows, 100), 1), 1000)
    ) z), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_movements"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_value_movements"(uuid, integer) to authenticated, service_role;

-- What a customer holds: one row per wallet that is not closed, with its
-- balance and the next expiry.
create or replace function "better_supabase"."value_balances"(tenant uuid, party_type text, party_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', value_balances.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('walletId', x."id", 'kind', x."kind", 'unit', x."unit", 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text,
      'nextExpiry', (select min(b."expires_at") from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and b."remaining" > 0 and b."expires_at" > now()))
      order by x."kind", x."unit")
    from "better_supabase"."value_wallets" x
    where x."tenant_id" = value_balances.tenant and x."party_type" = value_balances.party_type and x."party_id" = value_balances.party_id and x."status" <> 'closed'
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."value_balances"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."value_balances"(uuid, text, text) to authenticated, service_role;

-- The liability for stored value that was paid for: per currency, what was
-- paid in, what already went to revenue or back to customers, and what is
-- outstanding. Plus the units outstanding per unit, which an expiry will
-- release. It is the balance of deferred revenue that stored value accounts
-- for.
create or replace function "better_supabase"."stored_value_liability"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', stored_value_liability.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return jsonb_build_object(
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'paid', z.paid::text, 'released', z.released::text, 'refunded', z.refunded::text,
        'outstanding', (z.paid - z.released - z.refunded)::text) order by z.currency)
      from (
        select x."funding_currency" as currency, sum(x."paid") as paid, sum(x."released") as released, sum(x."refunded") as refunded
        from "better_supabase"."value_lots" x where x."tenant_id" = stored_value_liability.tenant and x."paid" > 0 group by x."funding_currency"
      ) z), '[]'::jsonb),
    'units', coalesce((
      select jsonb_agg(jsonb_build_object('unit', z.unit, 'outstanding', z.remaining::text) order by z.unit)
      from (
        select y."unit" as unit, sum(x."remaining") as remaining
        from "better_supabase"."value_lots" x join "better_supabase"."value_wallets" y on y."id" = x."wallet_id"
        where x."tenant_id" = stored_value_liability.tenant and x."status" = 'active' and x."remaining" > 0
        group by y."unit"
      ) z), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."stored_value_liability"(uuid) from public, anon;
grant execute on function "better_supabase"."stored_value_liability"(uuid) to authenticated, service_role;

-- The entry of paid stored value for accounting: bank against the deferred revenue the value stands for.
create or replace function "better_supabase"."accounting_stored_value_issue_lines"(source_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'organizationId', v."tenant_id",
    'entryDate', v."created_at"::date,
    'currency', x."funding_currency",
    'memo', 'Stored value sold', 'memoKey', 'accounting.stored_value_issue', 'memoParams', '{}'::jsonb,
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'bank', 'debit', x."paid"::text),
      jsonb_build_object('role', 'deferred_revenue', 'credit', x."paid"::text))
  )
  from "better_supabase"."value_movements" v
  join "better_supabase"."value_lots" x on x."id" = v."lot_id"
  where v."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."value_movements")."id") and v."kind" = 'issue' and x."paid" > 0
$$;
revoke execute on function "better_supabase"."accounting_stored_value_issue_lines"(text) from public, anon, authenticated;

-- The entry of paid stored value that was used or expired: deferred revenue against revenue. A restored use runs the other way.
create or replace function "better_supabase"."accounting_stored_value_release_lines"(source_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'organizationId', v."tenant_id",
    'entryDate', v."created_at"::date,
    'currency', v."currency",
    'memo', 'Stored value used', 'memoKey', 'accounting.stored_value_release', 'memoParams', '{}'::jsonb,
    'lines', case when v."revenue_amount" > 0 then jsonb_build_array(
      jsonb_build_object('role', 'deferred_revenue', 'debit', v."revenue_amount"::text),
      jsonb_build_object('role', 'revenue', 'credit', v."revenue_amount"::text))
    else jsonb_build_array(
      jsonb_build_object('role', 'revenue', 'debit', (-v."revenue_amount")::text),
      jsonb_build_object('role', 'deferred_revenue', 'credit', (-v."revenue_amount")::text)) end
  )
  from "better_supabase"."value_movements" v
  where v."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."value_movements")."id") and v."revenue_amount" <> 0
$$;
revoke execute on function "better_supabase"."accounting_stored_value_release_lines"(text) from public, anon, authenticated;

-- The entry of paid stored value that was refunded: deferred revenue against bank.
create or replace function "better_supabase"."accounting_stored_value_refund_lines"(source_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'organizationId', v."tenant_id",
    'entryDate', v."created_at"::date,
    'currency', v."currency",
    'memo', 'Stored value refunded', 'memoKey', 'accounting.stored_value_refund', 'memoParams', '{}'::jsonb,
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'deferred_revenue', 'debit', v."refund_amount"::text),
      jsonb_build_object('role', 'bank', 'credit', v."refund_amount"::text))
  )
  from "better_supabase"."value_movements" v
  where v."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."value_movements")."id") and v."refund_amount" > 0
$$;
revoke execute on function "better_supabase"."accounting_stored_value_refund_lines"(text) from public, anon, authenticated;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."value_wallets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_wallets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_wallets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_wallets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_lots" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_lots" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_lots" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_lots" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_movements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_movements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_movements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_movements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."value_wallets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.value_wallets deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"value_wallet","event_prefix":"value_wallet"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.value_lots deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"value_lot","event_prefix":"value_lot"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.value_movements deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"value_movement","event_prefix":"value_movement"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block-data stored-value
-- @bsb-hash sha256:23400a55930bbff0caf06b7caf294847a2b71d7db60aa63b4fb7e55ba32471aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('stored-value', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block stored-value@1 managed
-- @bsb-hash sha256:e2563e721dcf63227a0bfc207d6622c6354a7bf29007482a069efbffd83e886d
-- Stored value for a tenant's own customers: store credit, prepaid packs of units such as lessons or hours, and gift cards redeemed by code, as lots with an expiry spent earliest expiry first, with balances, refunds, restores, an expiry job, ledger postings for every movement and a deferred revenue liability that releases to revenue as paid value is used or expires.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Stored value for a tenant's own customers: store credit, prepaid packs of
-- units (lessons, hours, visits) and gift cards, as lots with an expiry that
-- are spent earliest expiry first. Every movement posts on the ledger, and
-- value that was paid for is a deferred revenue liability that releases to
-- revenue as it is used or expires.

-- A balance a customer holds: store credit or a gift card in a currency, or a
-- prepaid pack in a currency or a unit such as lesson or hour. Credits and
-- packs belong to a party, one wallet per party, kind and unit. A gift card
-- stands alone: it keeps the hash of its code and the last four characters,
-- never the code. The balance lives in the lots; the ledger mirrors it on
-- one account per wallet.
create table "app_private"."value_wallets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "party_type" text,
  "party_id" text,
  "kind" text not null constraint bsb_value_wallets_kind_check check ("kind" in ('credit', 'pack', 'gift_card')),
  -- A currency (EUR, minor units) or, for a pack, a lowercase unit key (lesson).
  "unit" text not null constraint bsb_value_wallets_unit_check check ("unit" ~ '^[A-Z]{3}$' or "unit" ~ '^[a-z][a-z0-9_.-]{0,40}$'),
  "name" text not null constraint bsb_value_wallets_name_check check (length("name") >= 1 and length("name") <= 200),
  "status" text not null default 'active' constraint bsb_value_wallets_status_check check ("status" in ('active', 'closed')),
  "code_hash" text,
  "code_hint" text,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_value_wallets_check check (("party_type" is null) = ("party_id" is null)),
  constraint bsb_value_wallets_check1 check ("kind" = 'gift_card' or "party_type" is not null),
  constraint bsb_value_wallets_check2 check (("kind" = 'gift_card') = ("code_hash" is not null)),
  constraint bsb_value_wallets_check3 check ("kind" = 'pack' or "unit" ~ '^[A-Z]{3}$')
);
create unique index "value_wallets_party_key" on "app_private"."value_wallets" ("tenant_id", "kind", "unit", "party_type", "party_id") where "kind" <> 'gift_card';
create unique index "value_wallets_code_key" on "app_private"."value_wallets" ("tenant_id", "code_hash") where "code_hash" is not null;
create index "value_wallets_party_idx" on "app_private"."value_wallets" ("tenant_id", "party_type", "party_id");
alter table "app_private"."value_wallets" enable row level security;
revoke all on "app_private"."value_wallets" from public, anon, authenticated;
grant select on "app_private"."value_wallets" to authenticated;
grant all on "app_private"."value_wallets" to service_role;
create policy bsb_value_wallets_read on "app_private"."value_wallets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- One issue of value into a wallet. quantity is minor units for money and
-- whole units for a pack. paid is what the customer paid for it, in
-- funding_currency: it is the liability the lot stands for, and released and
-- refunded add up to it as the lot is used, expires or is refunded. Lots are
-- spent earliest expiry first.
create table "app_private"."value_lots" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "wallet_id" uuid not null,
  "quantity" bigint not null constraint bsb_value_lots_quantity_check check ("quantity" > 0),
  "remaining" bigint not null constraint bsb_value_lots_remaining_check check ("remaining" >= 0),
  "paid" bigint not null default 0 constraint bsb_value_lots_paid_check check ("paid" >= 0),
  "funding_currency" char(3) constraint bsb_value_lots_funding_currency_check check ("funding_currency" is null or "funding_currency" ~ '^[A-Z]{3}$'),
  "released" bigint not null default 0 constraint bsb_value_lots_released_check check ("released" >= 0),
  "refunded" bigint not null default 0 constraint bsb_value_lots_refunded_check check ("refunded" >= 0),
  "expires_at" timestamptz,
  "status" text not null default 'active' constraint bsb_value_lots_status_check check ("status" in ('active', 'exhausted', 'expired')),
  "source" text not null default 'grant' constraint bsb_value_lots_source_check check ("source" in ('purchase', 'grant', 'adjustment', 'migration')),
  "reference_type" text constraint bsb_value_lots_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_lots_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "note" text constraint bsb_value_lots_note_check check ("note" is null or length("note") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "wallet_id") references "app_private"."value_wallets" ("tenant_id", "id") on delete cascade,
  unique ("tenant_id", "id"),
  constraint bsb_value_lots_check check ("remaining" <= "quantity"),
  constraint bsb_value_lots_check1 check ("paid" = 0 or "funding_currency" is not null),
  constraint bsb_value_lots_check2 check ("released" + "refunded" <= "paid")
);
create index "value_lots_spend_idx" on "app_private"."value_lots" ("wallet_id", "expires_at") where "status" = 'active' and "remaining" > 0;
create index "value_lots_wallet_idx" on "app_private"."value_lots" ("tenant_id", "wallet_id");
create index "value_lots_expiry_idx" on "app_private"."value_lots" ("tenant_id", "expires_at") where "status" = 'active' and "remaining" > 0 and "expires_at" is not null;
alter table "app_private"."value_lots" enable row level security;
revoke all on "app_private"."value_lots" from public, anon, authenticated;
grant select on "app_private"."value_lots" to authenticated;
grant all on "app_private"."value_lots" to service_role;
create policy bsb_value_lots_read on "app_private"."value_lots"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- The append-only history of a wallet. kind is issue, consume, expire, refund
-- or restore (which undoes a consume). revenue_amount is the paid share that
-- went to revenue (negative on a restore), refund_amount the paid share paid
-- back. request_key and slice make a repeated request return the first
-- result: one request that spans several lots writes one movement per lot.
create table "app_private"."value_movements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "wallet_id" uuid not null,
  "lot_id" uuid,
  "kind" text not null constraint bsb_value_movements_kind_check check ("kind" in ('issue', 'consume', 'expire', 'refund', 'restore')),
  "quantity" bigint not null constraint bsb_value_movements_quantity_check check ("quantity" > 0),
  "revenue_amount" bigint not null default 0,
  "refund_amount" bigint not null default 0 constraint bsb_value_movements_refund_amount_check check ("refund_amount" >= 0),
  "currency" char(3),
  "balance_after" bigint not null default 0,
  "reference_type" text constraint bsb_value_movements_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_movements_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "restores_id" uuid,
  "request_key" text constraint bsb_value_movements_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "slice" integer not null default 0,
  "note" text constraint bsb_value_movements_note_check check ("note" is null or length("note") <= 2000),
  "ledger_transaction_id" uuid,
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("tenant_id", "wallet_id") references "app_private"."value_wallets" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "lot_id") references "app_private"."value_lots" ("tenant_id", "id") on delete cascade,
  foreign key ("restores_id") references "app_private"."value_movements" ("id") on delete restrict
);
create unique index "value_movements_request_key" on "app_private"."value_movements" ("tenant_id", "kind", "request_key", "slice") where "request_key" is not null;
create unique index "value_movements_restore_key" on "app_private"."value_movements" ("restores_id") where "restores_id" is not null;
create index "value_movements_wallet_idx" on "app_private"."value_movements" ("tenant_id", "wallet_id", "created_at" desc);
create index "value_movements_lot_idx" on "app_private"."value_movements" ("tenant_id", "lot_id") where "lot_id" is not null;
alter table "app_private"."value_movements" enable row level security;
revoke all on "app_private"."value_movements" from public, anon, authenticated;
grant select on "app_private"."value_movements" to authenticated;
grant all on "app_private"."value_movements" to service_role;
create policy bsb_value_movements_read on "app_private"."value_movements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- Finds or opens the wallet an item names and returns { walletId, code }. A
-- gift card is always opened new, with a random code that only this call can
-- show: the table keeps its hash and its last four characters. Credits and
-- packs belong to a party, one wallet per party, kind and unit. Internal.
create or replace function "app_private"."value_wallet_for"(tenant uuid, item jsonb, fields jsonb default null)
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
  v_wallet "app_private"."value_wallets"%rowtype;
  v_code text;
begin
  if nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "app_private"."value_wallets" x
      where x."id" = (item ->> 'walletId')::uuid and x."tenant_id" = value_wallet_for.tenant for update;
    if not found then
      raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
    end if;
    return jsonb_build_object('walletId', v_wallet."id", 'code', null);
  end if;
  if v_kind is null or v_kind not in ('credit', 'pack', 'gift_card') or v_unit is null
    or not (v_unit ~ '^[A-Z]{3}$' or (v_kind = 'pack' and v_unit ~ '^[a-z][a-z0-9_.-]{0,40}$')) then
    raise exception 'a wallet is a credit or gift card in a currency (EUR), or a pack in a currency or a unit key (lesson)' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_type is not null and not false then
    raise exception 'the customer is unknown or not in this organization' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' and v_type is null then
    raise exception 'a credit or pack belongs to a customer' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' then
    select * into v_wallet from "app_private"."value_wallets" x
      where x."tenant_id" = value_wallet_for.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = v_type and x."party_id" = v_id for update;
    if found then
      return jsonb_build_object('walletId', v_wallet."id", 'code', null);
    end if;
  else
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  end if;
  insert into "app_private"."value_wallets" ("tenant_id", "party_type", "party_id", "kind", "unit", "name", "code_hash", "code_hint", "metadata", "created_by")
  values (value_wallet_for.tenant, v_type, v_id, v_kind, v_unit, coalesce(nullif(trim(item ->> 'name'), ''), left(initcap(replace(v_kind, '_', ' ')) || ' ' || v_unit, 200)),
    case when v_code is null then null else encode(sha256(convert_to(v_code, 'utf8')), 'hex') end,
    case when v_code is null then null else right(v_code, 4) end,
    coalesce(item -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_wallet;
  null;
  return jsonb_build_object('walletId', v_wallet."id", 'code', case when v_code is null then null else substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4) end);
end;
$$;
revoke execute on function "app_private"."value_wallet_for"(uuid, jsonb, jsonb) from public, anon, authenticated;

-- Takes quantity out of one lot, as a consume, an expiry or a refund, and
-- returns the movement. The paid share of what leaves is the lot's paid
-- amount times the units removed so far over its quantity, rounded down and
-- differenced, so the shares add up to exactly what was paid. Internal.
create or replace function "app_private"."value_lot_remove"(lot_id uuid, take bigint, kind text, request_key text, slice integer, reference_type text, reference_id text, note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "app_private"."value_lots"%rowtype;
  v_wallet "app_private"."value_wallets"%rowtype;
  v_move "app_private"."value_movements"%rowtype;
  v_before bigint;
  v_portion bigint;
  v_left bigint;
  v_entry uuid;
begin
  select * into v_lot from "app_private"."value_lots" x where x."id" = value_lot_remove.lot_id for update;
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = v_lot."wallet_id";
  v_before := v_lot."quantity" - v_lot."remaining";
  v_portion := (floor(v_lot."paid"::numeric * (v_before + value_lot_remove.take) / v_lot."quantity")
    - floor(v_lot."paid"::numeric * v_before / v_lot."quantity"))::bigint;
  v_left := v_lot."remaining" - value_lot_remove.take;
  update "app_private"."value_lots" x set "remaining" = v_left,
      "released" = x."released" + case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
      "refunded" = x."refunded" + case when value_lot_remove.kind = 'refund' then v_portion else 0 end,
      "status" = case when v_left > 0 then x."status" when value_lot_remove.kind = 'expire' then 'expired' else 'exhausted' end
    where x."id" = v_lot."id";
  insert into "app_private"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "refund_amount", "currency", "balance_after",
    "reference_type", "reference_id", "request_key", "slice", "note", "actor_id")
  values (v_lot."tenant_id", v_lot."wallet_id", v_lot."id", value_lot_remove.kind, value_lot_remove.take,
    case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
    case when value_lot_remove.kind = 'refund' then v_portion else 0 end, v_lot."funding_currency", 0,
    value_lot_remove.reference_type, value_lot_remove.reference_id, value_lot_remove.request_key, value_lot_remove.slice, value_lot_remove.note, auth.uid())
  returning * into v_move;
  update "app_private"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_move."wallet_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.removed',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', -value_lot_remove.take),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(-value_lot_remove.take))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "app_private"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  
  if value_lot_remove.kind = 'consume' then
    null;
  elsif value_lot_remove.kind = 'expire' then
    null;
  else
    null;
  end if;
  return v_move."id";
end;
$$;
revoke execute on function "app_private"."value_lot_remove"(uuid, bigint, text, text, integer, text, text, text) from public, anon, authenticated;

-- Issues stored value into a wallet: a new lot, with an optional expiry and
-- the money paid for it. item: { walletId } or { partyType, partyId, kind,
-- unit }, or { kind: 'gift_card', unit } for a new card; quantity (minor
-- units for money, whole units for a pack), expiresAt, paid and fundingCurrency
-- (what the customer paid, in minor units, which books to deferred revenue),
-- source (purchase, grant, adjustment, migration), referenceType, referenceId,
-- requestKey (a repeat returns the first result), note, name, metadata. A new
-- gift card's code is in the result once and never again.
-- @bsb-human-only
create or replace function "app_private"."issue_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_found jsonb;
  v_wallet "app_private"."value_wallets"%rowtype;
  v_lot "app_private"."value_lots"%rowtype;
  v_move "app_private"."value_movements"%rowtype;
  v_qty bigint := (item ->> 'quantity')::bigint;
  v_paid bigint := coalesce((item ->> 'paid')::bigint, 0);
  v_currency text := upper(nullif(item ->> 'fundingCurrency', ''));
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_key text := nullif(item ->> 'requestKey', '');
  v_source text;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', issue_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_key is not null then
    select x.* into v_move from "app_private"."value_movements" x
      where x."tenant_id" = issue_stored_value.tenant and x."request_key" = v_key and x."kind" = 'issue';
    if found then
      select * into v_wallet from "app_private"."value_wallets" x where x."id" = v_move."wallet_id";
      select * into v_lot from "app_private"."value_lots" x where x."id" = v_move."lot_id";
      return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', null);
    end if;
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_paid < 0 then
    raise exception 'paid must be zero or more' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_issue"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using issue_stored_value.tenant, v_qty;
    end if;
  end;
  v_found := "app_private"."value_wallet_for"(issue_stored_value.tenant, item);
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = (v_found ->> 'walletId')::uuid for update;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  if v_paid > 0 and v_currency is null then
    v_currency := case when v_wallet."unit" ~ '^[A-Z]{3}$' then v_wallet."unit" end;
  end if;
  if v_paid > 0 and v_currency is null then
    raise exception 'paid on a pack in units needs fundingCurrency' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_expires is null and v_wallet."kind" = 'gift_card' and 0 > 0 then
    v_expires := now() + make_interval(days => 0);
  end if;
  v_source := coalesce(nullif(item ->> 'source', ''), case when v_paid > 0 then 'purchase' else 'grant' end);
  insert into "app_private"."value_lots" ("tenant_id", "wallet_id", "quantity", "remaining", "paid", "funding_currency", "expires_at", "source",
    "reference_type", "reference_id", "note", "created_by")
  values (v_wallet."tenant_id", v_wallet."id", v_qty, v_qty, v_paid, case when v_paid > 0 then v_currency end, v_expires, v_source,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''), auth.uid())
  returning * into v_lot;
  insert into "app_private"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "currency", "balance_after", "reference_type", "reference_id",
    "request_key", "slice", "note", "actor_id")
  values (v_wallet."tenant_id", v_wallet."id", v_lot."id", 'issue', v_qty, v_lot."funding_currency", 0, v_lot."reference_type", v_lot."reference_id",
    v_key, 0, v_lot."note", auth.uid())
  returning * into v_move;
  update "app_private"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.issued',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_qty),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_qty))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "app_private"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_issue"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_move."id";
    end if;
  end;
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', v_found ->> 'code');
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'stored value needs a quantity above zero, a paid amount of zero or more, valid dates and a valid wallet' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "app_private"."issue_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."issue_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Spends quantity from a wallet, earliest expiry first. item: { walletId } or
-- { code } (a gift card) or { partyType, partyId, kind, unit }; quantity;
-- referenceType and referenceId (the booking or invoice it pays for);
-- requestKey (a repeat returns the first result); note. Fails with
-- STORED_VALUE_INSUFFICIENT when the usable balance is short, and uses
-- nothing then. A lot that is past its expiry is not spent.
-- @bsb-human-only
create or replace function "app_private"."consume_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "app_private"."value_wallets"%rowtype;
  v_lot "app_private"."value_lots"%rowtype;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', consume_stored_value.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if nullif(item ->> 'code', '') is not null then
    select * into v_wallet from "app_private"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant
        and x."code_hash" = encode(sha256(convert_to(upper(replace(item ->> 'code', '-', '')), 'utf8')), 'hex') for update;
  elsif nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "app_private"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  else
    select * into v_wallet from "app_private"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = item ->> 'partyType' and x."party_id" = item ->> 'partyId' for update;
  end if;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "app_private"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'consume') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "app_private"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'consume'), '[]'::jsonb));
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_consume"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using v_wallet."id", v_qty;
    end if;
  end;
  if (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) < v_qty then
    raise exception 'the wallet holds less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_INSUFFICIENT';
  end if;
  v_left := v_qty;
  for v_lot in
    select * from "app_private"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", v_left);
    v_id := "app_private"."value_lot_remove"(v_lot."id", v_take, 'consume', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "app_private"."value_movements" y where y."id" = any(v_ids);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'stored value needs a quantity above zero and valid ids' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "app_private"."consume_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."consume_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Takes unused paid value back. item: { walletId } with lotId (one lot) or
-- without (every lot that was paid for), quantity (default all that remains),
-- requestKey, note. Free value is not refundable. The paid share of what is
-- refunded is returned in refundAmount and books as deferred revenue against
-- bank.
-- @bsb-human-only
create or replace function "app_private"."refund_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "app_private"."value_wallets"%rowtype;
  v_lot "app_private"."value_lots"%rowtype;
  v_want bigint := (item ->> 'quantity')::bigint;
  v_key text := nullif(item ->> 'requestKey', '');
  v_take bigint;
  v_slice integer := 0;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', refund_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "app_private"."value_wallets" x
    where x."tenant_id" = refund_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "app_private"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'refund') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "app_private"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'refund'), '[]'::jsonb));
  end if;
  if v_want is not null and v_want <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if exists (select 1 from "app_private"."value_lots" x where x."wallet_id" = v_wallet."id" and x."paid" = 0
      and x."id" = nullif(item ->> 'lotId', '')::uuid) then
    raise exception 'value that was granted free cannot be refunded' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  for v_lot in
    select * from "app_private"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0 and x."paid" > 0
      and (nullif(item ->> 'lotId', '') is null or x."id" = (item ->> 'lotId')::uuid)
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", coalesce(v_want, v_lot."remaining"));
    v_id := "app_private"."value_lot_remove"(v_lot."id", v_take, 'refund', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_want := case when v_want is null then null else v_want - v_take end;
    exit when v_want = 0;
  end loop;
  if v_want is not null and v_want > 0 or cardinality(v_ids) = 0 then
    raise exception 'the wallet holds no paid value to refund, or less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "app_private"."value_movements" y where y."id" = any(v_ids);
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a refund needs a wallet and a quantity above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "app_private"."refund_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."refund_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Gives back what a consume movement took, to the lot it came from. The lot
-- must not have expired or been refunded. Books the release back.
-- @bsb-human-only
create or replace function "app_private"."restore_stored_value"(movement_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old "app_private"."value_movements"%rowtype;
  v_move "app_private"."value_movements"%rowtype;
  v_wallet "app_private"."value_wallets"%rowtype;
  v_lot "app_private"."value_lots"%rowtype;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "app_private"."value_movements" x where x."id" = restore_stored_value.movement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'stored_value.redeem'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = v_old."wallet_id" for update;
  select * into v_lot from "app_private"."value_lots" x where x."id" = v_old."lot_id" for update;
  if v_old."kind" <> 'consume' then
    raise exception 'only a consume movement can be restored' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if exists (select 1 from "app_private"."value_movements" x where x."restores_id" = v_old."id") then
    raise exception 'the movement was restored already' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if v_lot."status" = 'expired' or v_lot."refunded" > 0 or v_wallet."status" <> 'active' then
    raise exception 'the lot expired or was refunded, or the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  update "app_private"."value_lots" x set "remaining" = x."remaining" + v_old."quantity", "released" = x."released" - v_old."revenue_amount",
      "status" = 'active'
    where x."id" = v_lot."id";
  insert into "app_private"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "currency", "balance_after", "reference_type", "reference_id",
    "restores_id", "request_key", "slice", "note", "actor_id")
  values (v_old."tenant_id", v_old."wallet_id", v_old."lot_id", 'restore', v_old."quantity", -v_old."revenue_amount", v_old."currency", 0, v_old."reference_type", v_old."reference_id",
    v_old."id", null, 0, nullif(restore_stored_value.note, ''), auth.uid())
  returning * into v_move;
  update "app_private"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.restored',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_old."quantity"),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_old."quantity"))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "app_private"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  return jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at");
end;
$$;
revoke execute on function "app_private"."restore_stored_value"(uuid, text) from public, anon;
grant execute on function "app_private"."restore_stored_value"(uuid, text) to authenticated, service_role;

-- Expires every lot whose expiry has passed (as_of, now by default): what is
-- left of it leaves the wallet, and the paid share of it goes to revenue.
-- Returns the lots it expired. A cron job holds manage.
create or replace function "app_private"."expire_stored_value"(tenant uuid, as_of timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "app_private"."value_lots"%rowtype;
  v_id uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', expire_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  for v_lot in
    select * from "app_private"."value_lots" x
    where x."tenant_id" = expire_stored_value.tenant and x."status" = 'active' and x."remaining" > 0
      and x."expires_at" <= coalesce(expire_stored_value.as_of, now())
    order by x."expires_at", x."id"
    for update skip locked
  loop
    v_id := "app_private"."value_lot_remove"(v_lot."id", v_lot."remaining", 'expire', null, 0, null, null, null);
    v_out := v_out || jsonb_build_array(jsonb_build_object('lotId', v_lot."id", 'walletId', v_lot."wallet_id", 'movementId', v_id, 'quantity', v_lot."remaining"::text));
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_expire"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using expire_stored_value.tenant;
    end if;
  end;
  return v_out;
end;
$$;
revoke execute on function "app_private"."expire_stored_value"(uuid, timestamptz) from public, anon;
grant execute on function "app_private"."expire_stored_value"(uuid, timestamptz) to authenticated, service_role;

-- Closes a wallet: it takes no more value and gives none. Nothing may be left
-- in it, so refund or spend the balance first.
create or replace function "app_private"."close_value_wallet"(wallet_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "app_private"."value_wallets"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = close_value_wallet.wallet_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.manage'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_wallet."status" = 'closed' then
    return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
  end if;
  if (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) > 0 then
    raise exception 'the wallet still holds value' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_EMPTY';
  end if;
  update "app_private"."value_wallets" x set "status" = 'closed', "updated_at" = now() where x."id" = v_wallet."id" returning * into v_wallet;
  null;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "app_private"."close_value_wallet"(uuid, text) from public, anon;
grant execute on function "app_private"."close_value_wallet"(uuid, text) to authenticated, service_role;

create or replace function "app_private"."get_value_wallet"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "app_private"."value_wallets"%rowtype;
begin
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = get_value_wallet.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "app_private"."get_value_wallet"(uuid) from public, anon;
grant execute on function "app_private"."get_value_wallet"(uuid) to authenticated, service_role;

-- A gift card by its code, with its balance, for the till or the portal.
-- Spending it needs redeem. An unknown code returns null, whatever the case
-- or the dashes.
create or replace function "app_private"."find_gift_card"(tenant uuid, code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "app_private"."value_wallets"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', find_gift_card.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "app_private"."value_wallets" x
    where x."tenant_id" = find_gift_card.tenant
      and x."code_hash" = encode(sha256(convert_to(upper(replace(coalesce(find_gift_card.code, ''), '-', '')), 'utf8')), 'hex');
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "app_private"."find_gift_card"(uuid, text) from public, anon;
grant execute on function "app_private"."find_gift_card"(uuid, text) to authenticated, service_role;

-- Wallets, newest first. filters is { kind, unit, status, partyType, partyId
-- (each a value or a list), search, sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749).
create or replace function "app_private"."list_value_wallets"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_value_wallets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_value_wallets.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind', 'unit', 'status') then
      raise exception 'facet is one of kind, unit, status' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text when 'unit' then (x."unit")::text when 'status' then (x."status")::text end) as v
      from "app_private"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_value_wallets"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_value_wallets"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."list_value_lots"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "app_private"."value_wallets"%rowtype;
begin
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = list_value_lots.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'quantity', y."quantity"::text,
      'remaining', y."remaining"::text, 'paid', y."paid"::text, 'fundingCurrency', y."funding_currency", 'released', y."released"::text,
      'refunded', y."refunded"::text, 'expiresAt', y."expires_at", 'status', y."status", 'source', y."source",
      'referenceType', y."reference_type", 'referenceId', y."reference_id", 'note', y."note", 'createdAt', y."created_at") order by y."expires_at" nulls last, y."created_at", y."id") from "app_private"."value_lots" y where y."wallet_id" = v_wallet."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_value_lots"(uuid) from public, anon;
grant execute on function "app_private"."list_value_lots"(uuid) to authenticated, service_role;

create or replace function "app_private"."list_value_movements"(wallet_id uuid, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "app_private"."value_wallets"%rowtype;
begin
  select * into v_wallet from "app_private"."value_wallets" x where x."id" = list_value_movements.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.created_at desc, z.id) from (
      select y."id" as id, y."created_at" as created_at, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") as item from "app_private"."value_movements" y
      where y."wallet_id" = v_wallet."id"
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_value_movements.max_rows, 100), 1), 1000)
    ) z), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_value_movements"(uuid, integer) from public, anon;
grant execute on function "app_private"."list_value_movements"(uuid, integer) to authenticated, service_role;

-- What a customer holds: one row per wallet that is not closed, with its
-- balance and the next expiry.
create or replace function "app_private"."value_balances"(tenant uuid, party_type text, party_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', value_balances.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('walletId', x."id", 'kind', x."kind", 'unit', x."unit", 'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text,
      'nextExpiry', (select min(b."expires_at") from "app_private"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and b."remaining" > 0 and b."expires_at" > now()))
      order by x."kind", x."unit")
    from "app_private"."value_wallets" x
    where x."tenant_id" = value_balances.tenant and x."party_type" = value_balances.party_type and x."party_id" = value_balances.party_id and x."status" <> 'closed'
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."value_balances"(uuid, text, text) from public, anon;
grant execute on function "app_private"."value_balances"(uuid, text, text) to authenticated, service_role;

-- The liability for stored value that was paid for: per currency, what was
-- paid in, what already went to revenue or back to customers, and what is
-- outstanding. Plus the units outstanding per unit, which an expiry will
-- release. It is the balance of deferred revenue that stored value accounts
-- for.
create or replace function "app_private"."stored_value_liability"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', stored_value_liability.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return jsonb_build_object(
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'paid', z.paid::text, 'released', z.released::text, 'refunded', z.refunded::text,
        'outstanding', (z.paid - z.released - z.refunded)::text) order by z.currency)
      from (
        select x."funding_currency" as currency, sum(x."paid") as paid, sum(x."released") as released, sum(x."refunded") as refunded
        from "app_private"."value_lots" x where x."tenant_id" = stored_value_liability.tenant and x."paid" > 0 group by x."funding_currency"
      ) z), '[]'::jsonb),
    'units', coalesce((
      select jsonb_agg(jsonb_build_object('unit', z.unit, 'outstanding', z.remaining::text) order by z.unit)
      from (
        select y."unit" as unit, sum(x."remaining") as remaining
        from "app_private"."value_lots" x join "app_private"."value_wallets" y on y."id" = x."wallet_id"
        where x."tenant_id" = stored_value_liability.tenant and x."status" = 'active' and x."remaining" > 0
        group by y."unit"
      ) z), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."stored_value_liability"(uuid) from public, anon;
grant execute on function "app_private"."stored_value_liability"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."value_wallets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."value_wallets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."value_wallets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."value_wallets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."value_lots" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."value_lots" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."value_lots" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."value_lots" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."value_movements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."value_movements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."value_movements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."value_movements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."value_wallets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block-data stored-value
-- @bsb-hash sha256:23400a55930bbff0caf06b7caf294847a2b71d7db60aa63b4fb7e55ba32471aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('stored-value', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block stored-value@1 managed
-- @bsb-hash sha256:c093e43e50b840a6766bc01c9d62718f4a62017669dddca98a2d8b4f8a75029f
-- Stored value for a tenant's own customers: store credit, prepaid packs of units such as lessons or hours, and gift cards redeemed by code, as lots with an expiry spent earliest expiry first, with balances, refunds, restores, an expiry job, ledger postings for every movement and a deferred revenue liability that releases to revenue as paid value is used or expires.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Stored value for a tenant's own customers: store credit, prepaid packs of
-- units (lessons, hours, visits) and gift cards, as lots with an expiry that
-- are spent earliest expiry first. Every movement posts on the ledger, and
-- value that was paid for is a deferred revenue liability that releases to
-- revenue as it is used or expires.

-- A balance a customer holds: store credit or a gift card in a currency, or a
-- prepaid pack in a currency or a unit such as lesson or hour. Credits and
-- packs belong to a party, one wallet per party, kind and unit. A gift card
-- stands alone: it keeps the hash of its code and the last four characters,
-- never the code. The balance lives in the lots; the ledger mirrors it on
-- one account per wallet.
create table "better_supabase"."value_wallets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "party_type" text,
  "party_id" text,
  "kind" text not null constraint bsb_value_wallets_kind_check check ("kind" in ('credit', 'pack', 'gift_card')),
  -- A currency (EUR, minor units) or, for a pack, a lowercase unit key (lesson).
  "unit" text not null constraint bsb_value_wallets_unit_check check ("unit" ~ '^[A-Z]{3}$' or "unit" ~ '^[a-z][a-z0-9_.-]{0,40}$'),
  "name" text not null constraint bsb_value_wallets_name_check check (length("name") >= 1 and length("name") <= 200),
  "status" text not null default 'active' constraint bsb_value_wallets_status_check check ("status" in ('active', 'closed')),
  "code_hash" text,
  "code_hint" text,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_value_wallets_check check (("party_type" is null) = ("party_id" is null)),
  constraint bsb_value_wallets_check1 check ("kind" = 'gift_card' or "party_type" is not null),
  constraint bsb_value_wallets_check2 check (("kind" = 'gift_card') = ("code_hash" is not null)),
  constraint bsb_value_wallets_check3 check ("kind" = 'pack' or "unit" ~ '^[A-Z]{3}$')
);
create unique index "value_wallets_party_key" on "better_supabase"."value_wallets" ("tenant_id", "kind", "unit", "party_type", "party_id") where "kind" <> 'gift_card';
create unique index "value_wallets_code_key" on "better_supabase"."value_wallets" ("tenant_id", "code_hash") where "code_hash" is not null;
create index "value_wallets_party_idx" on "better_supabase"."value_wallets" ("tenant_id", "party_type", "party_id");
alter table "better_supabase"."value_wallets" enable row level security;
revoke all on "better_supabase"."value_wallets" from public, anon, authenticated;
grant select on "better_supabase"."value_wallets" to authenticated;
grant all on "better_supabase"."value_wallets" to service_role;
create policy bsb_value_wallets_read on "better_supabase"."value_wallets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- One issue of value into a wallet. quantity is minor units for money and
-- whole units for a pack. paid is what the customer paid for it, in
-- funding_currency: it is the liability the lot stands for, and released and
-- refunded add up to it as the lot is used, expires or is refunded. Lots are
-- spent earliest expiry first.
create table "better_supabase"."value_lots" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "wallet_id" uuid not null,
  "quantity" bigint not null constraint bsb_value_lots_quantity_check check ("quantity" > 0),
  "remaining" bigint not null constraint bsb_value_lots_remaining_check check ("remaining" >= 0),
  "paid" bigint not null default 0 constraint bsb_value_lots_paid_check check ("paid" >= 0),
  "funding_currency" char(3) constraint bsb_value_lots_funding_currency_check check ("funding_currency" is null or "funding_currency" ~ '^[A-Z]{3}$'),
  "released" bigint not null default 0 constraint bsb_value_lots_released_check check ("released" >= 0),
  "refunded" bigint not null default 0 constraint bsb_value_lots_refunded_check check ("refunded" >= 0),
  "expires_at" timestamptz,
  "status" text not null default 'active' constraint bsb_value_lots_status_check check ("status" in ('active', 'exhausted', 'expired')),
  "source" text not null default 'grant' constraint bsb_value_lots_source_check check ("source" in ('purchase', 'grant', 'adjustment', 'migration')),
  "reference_type" text constraint bsb_value_lots_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_lots_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "note" text constraint bsb_value_lots_note_check check ("note" is null or length("note") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "wallet_id") references "better_supabase"."value_wallets" ("tenant_id", "id") on delete cascade,
  unique ("tenant_id", "id"),
  constraint bsb_value_lots_check check ("remaining" <= "quantity"),
  constraint bsb_value_lots_check1 check ("paid" = 0 or "funding_currency" is not null),
  constraint bsb_value_lots_check2 check ("released" + "refunded" <= "paid")
);
create index "value_lots_spend_idx" on "better_supabase"."value_lots" ("wallet_id", "expires_at") where "status" = 'active' and "remaining" > 0;
create index "value_lots_wallet_idx" on "better_supabase"."value_lots" ("tenant_id", "wallet_id");
create index "value_lots_expiry_idx" on "better_supabase"."value_lots" ("tenant_id", "expires_at") where "status" = 'active' and "remaining" > 0 and "expires_at" is not null;
alter table "better_supabase"."value_lots" enable row level security;
revoke all on "better_supabase"."value_lots" from public, anon, authenticated;
grant select on "better_supabase"."value_lots" to authenticated;
grant all on "better_supabase"."value_lots" to service_role;
create policy bsb_value_lots_read on "better_supabase"."value_lots"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- The append-only history of a wallet. kind is issue, consume, expire, refund
-- or restore (which undoes a consume). revenue_amount is the paid share that
-- went to revenue (negative on a restore), refund_amount the paid share paid
-- back. request_key and slice make a repeated request return the first
-- result: one request that spans several lots writes one movement per lot.
create table "better_supabase"."value_movements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "wallet_id" uuid not null,
  "lot_id" uuid,
  "kind" text not null constraint bsb_value_movements_kind_check check ("kind" in ('issue', 'consume', 'expire', 'refund', 'restore')),
  "quantity" bigint not null constraint bsb_value_movements_quantity_check check ("quantity" > 0),
  "revenue_amount" bigint not null default 0,
  "refund_amount" bigint not null default 0 constraint bsb_value_movements_refund_amount_check check ("refund_amount" >= 0),
  "currency" char(3),
  "balance_after" bigint not null default 0,
  "reference_type" text constraint bsb_value_movements_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_movements_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "restores_id" uuid,
  "request_key" text constraint bsb_value_movements_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "slice" integer not null default 0,
  "note" text constraint bsb_value_movements_note_check check ("note" is null or length("note") <= 2000),
  "ledger_transaction_id" uuid,
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("tenant_id", "wallet_id") references "better_supabase"."value_wallets" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "lot_id") references "better_supabase"."value_lots" ("tenant_id", "id") on delete cascade,
  foreign key ("restores_id") references "better_supabase"."value_movements" ("id") on delete restrict
);
create unique index "value_movements_request_key" on "better_supabase"."value_movements" ("tenant_id", "kind", "request_key", "slice") where "request_key" is not null;
create unique index "value_movements_restore_key" on "better_supabase"."value_movements" ("restores_id") where "restores_id" is not null;
create index "value_movements_wallet_idx" on "better_supabase"."value_movements" ("tenant_id", "wallet_id", "created_at" desc);
create index "value_movements_lot_idx" on "better_supabase"."value_movements" ("tenant_id", "lot_id") where "lot_id" is not null;
alter table "better_supabase"."value_movements" enable row level security;
revoke all on "better_supabase"."value_movements" from public, anon, authenticated;
grant select on "better_supabase"."value_movements" to authenticated;
grant all on "better_supabase"."value_movements" to service_role;
create policy bsb_value_movements_read on "better_supabase"."value_movements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- Finds or opens the wallet an item names and returns { walletId, code }. A
-- gift card is always opened new, with a random code that only this call can
-- show: the table keeps its hash and its last four characters. Credits and
-- packs belong to a party, one wallet per party, kind and unit. Internal.
create or replace function "better_supabase"."value_wallet_for"(tenant uuid, item jsonb, fields jsonb default null)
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
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_code text;
begin
  if nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."id" = (item ->> 'walletId')::uuid and x."tenant_id" = value_wallet_for.tenant for update;
    if not found then
      raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
    end if;
    return jsonb_build_object('walletId', v_wallet."id", 'code', null);
  end if;
  if v_kind is null or v_kind not in ('credit', 'pack', 'gift_card') or v_unit is null
    or not (v_unit ~ '^[A-Z]{3}$' or (v_kind = 'pack' and v_unit ~ '^[a-z][a-z0-9_.-]{0,40}$')) then
    raise exception 'a wallet is a credit or gift card in a currency (EUR), or a pack in a currency or a unit key (lesson)' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_type is not null and not false then
    raise exception 'the customer is unknown or not in this organization' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' and v_type is null then
    raise exception 'a credit or pack belongs to a customer' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = value_wallet_for.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = v_type and x."party_id" = v_id for update;
    if found then
      return jsonb_build_object('walletId', v_wallet."id", 'code', null);
    end if;
  else
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  end if;
  insert into "better_supabase"."value_wallets" ("tenant_id", "party_type", "party_id", "kind", "unit", "name", "code_hash", "code_hint", "metadata", "created_by")
  values (value_wallet_for.tenant, v_type, v_id, v_kind, v_unit, coalesce(nullif(trim(item ->> 'name'), ''), left(initcap(replace(v_kind, '_', ' ')) || ' ' || v_unit, 200)),
    case when v_code is null then null else encode(sha256(convert_to(v_code, 'utf8')), 'hex') end,
    case when v_code is null then null else right(v_code, 4) end,
    coalesce(item -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_wallet;
  null;
  return jsonb_build_object('walletId', v_wallet."id", 'code', case when v_code is null then null else substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4) end);
end;
$$;
revoke execute on function "better_supabase"."value_wallet_for"(uuid, jsonb, jsonb) from public, anon, authenticated;

-- Takes quantity out of one lot, as a consume, an expiry or a refund, and
-- returns the movement. The paid share of what leaves is the lot's paid
-- amount times the units removed so far over its quantity, rounded down and
-- differenced, so the shares add up to exactly what was paid. Internal.
create or replace function "better_supabase"."value_lot_remove"(lot_id uuid, take bigint, kind text, request_key text, slice integer, reference_type text, reference_id text, note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_before bigint;
  v_portion bigint;
  v_left bigint;
  v_entry uuid;
begin
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = value_lot_remove.lot_id for update;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_lot."wallet_id";
  v_before := v_lot."quantity" - v_lot."remaining";
  v_portion := (floor(v_lot."paid"::numeric * (v_before + value_lot_remove.take) / v_lot."quantity")
    - floor(v_lot."paid"::numeric * v_before / v_lot."quantity"))::bigint;
  v_left := v_lot."remaining" - value_lot_remove.take;
  update "better_supabase"."value_lots" x set "remaining" = v_left,
      "released" = x."released" + case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
      "refunded" = x."refunded" + case when value_lot_remove.kind = 'refund' then v_portion else 0 end,
      "status" = case when v_left > 0 then x."status" when value_lot_remove.kind = 'expire' then 'expired' else 'exhausted' end
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "refund_amount", "currency", "balance_after",
    "reference_type", "reference_id", "request_key", "slice", "note", "actor_id")
  values (v_lot."tenant_id", v_lot."wallet_id", v_lot."id", value_lot_remove.kind, value_lot_remove.take,
    case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
    case when value_lot_remove.kind = 'refund' then v_portion else 0 end, v_lot."funding_currency", 0,
    value_lot_remove.reference_type, value_lot_remove.reference_id, value_lot_remove.request_key, value_lot_remove.slice, value_lot_remove.note, auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_move."wallet_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.removed',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', -value_lot_remove.take),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(-value_lot_remove.take))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  
  if value_lot_remove.kind = 'consume' then
    null;
  elsif value_lot_remove.kind = 'expire' then
    null;
  else
    null;
  end if;
  return v_move."id";
end;
$$;
revoke execute on function "better_supabase"."value_lot_remove"(uuid, bigint, text, text, integer, text, text, text) from public, anon, authenticated;

-- Issues stored value into a wallet: a new lot, with an optional expiry and
-- the money paid for it. item: { walletId } or { partyType, partyId, kind,
-- unit }, or { kind: 'gift_card', unit } for a new card; quantity (minor
-- units for money, whole units for a pack), expiresAt, paid and fundingCurrency
-- (what the customer paid, in minor units, which books to deferred revenue),
-- source (purchase, grant, adjustment, migration), referenceType, referenceId,
-- requestKey (a repeat returns the first result), note, name, metadata. A new
-- gift card's code is in the result once and never again.
-- @bsb-human-only
create or replace function "better_supabase"."issue_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_found jsonb;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_qty bigint := (item ->> 'quantity')::bigint;
  v_paid bigint := coalesce((item ->> 'paid')::bigint, 0);
  v_currency text := upper(nullif(item ->> 'fundingCurrency', ''));
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_key text := nullif(item ->> 'requestKey', '');
  v_source text;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', issue_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_key is not null then
    select x.* into v_move from "better_supabase"."value_movements" x
      where x."tenant_id" = issue_stored_value.tenant and x."request_key" = v_key and x."kind" = 'issue';
    if found then
      select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_move."wallet_id";
      select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_move."lot_id";
      return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', null);
    end if;
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_paid < 0 then
    raise exception 'paid must be zero or more' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_issue"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using issue_stored_value.tenant, v_qty;
    end if;
  end;
  v_found := "better_supabase"."value_wallet_for"(issue_stored_value.tenant, item);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = (v_found ->> 'walletId')::uuid for update;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  if v_paid > 0 and v_currency is null then
    v_currency := case when v_wallet."unit" ~ '^[A-Z]{3}$' then v_wallet."unit" end;
  end if;
  if v_paid > 0 and v_currency is null then
    raise exception 'paid on a pack in units needs fundingCurrency' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_expires is null and v_wallet."kind" = 'gift_card' and 0 > 0 then
    v_expires := now() + make_interval(days => 0);
  end if;
  v_source := coalesce(nullif(item ->> 'source', ''), case when v_paid > 0 then 'purchase' else 'grant' end);
  insert into "better_supabase"."value_lots" ("tenant_id", "wallet_id", "quantity", "remaining", "paid", "funding_currency", "expires_at", "source",
    "reference_type", "reference_id", "note", "created_by")
  values (v_wallet."tenant_id", v_wallet."id", v_qty, v_qty, v_paid, case when v_paid > 0 then v_currency end, v_expires, v_source,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''), auth.uid())
  returning * into v_lot;
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "currency", "balance_after", "reference_type", "reference_id",
    "request_key", "slice", "note", "actor_id")
  values (v_wallet."tenant_id", v_wallet."id", v_lot."id", 'issue', v_qty, v_lot."funding_currency", 0, v_lot."reference_type", v_lot."reference_id",
    v_key, 0, v_lot."note", auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.issued',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_qty),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_qty))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_issue"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_move."id";
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', v_found ->> 'code');
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'stored value needs a quantity above zero, a paid amount of zero or more, valid dates and a valid wallet' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Spends quantity from a wallet, earliest expiry first. item: { walletId } or
-- { code } (a gift card) or { partyType, partyId, kind, unit }; quantity;
-- referenceType and referenceId (the booking or invoice it pays for);
-- requestKey (a repeat returns the first result); note. Fails with
-- STORED_VALUE_INSUFFICIENT when the usable balance is short, and uses
-- nothing then. A lot that is past its expiry is not spent.
-- @bsb-human-only
create or replace function "better_supabase"."consume_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', consume_stored_value.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if nullif(item ->> 'code', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant
        and x."code_hash" = encode(sha256(convert_to(upper(replace(item ->> 'code', '-', '')), 'utf8')), 'hex') for update;
  elsif nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  else
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = item ->> 'partyType' and x."party_id" = item ->> 'partyId' for update;
  end if;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'consume') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'consume'), '[]'::jsonb));
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_consume"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using v_wallet."id", v_qty;
    end if;
  end;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) < v_qty then
    raise exception 'the wallet holds less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_INSUFFICIENT';
  end if;
  v_left := v_qty;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", v_left);
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'consume', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'stored value needs a quantity above zero and valid ids' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Takes unused paid value back. item: { walletId } with lotId (one lot) or
-- without (every lot that was paid for), quantity (default all that remains),
-- requestKey, note. Free value is not refundable. The paid share of what is
-- refunded is returned in refundAmount and books as deferred revenue against
-- bank.
-- @bsb-human-only
create or replace function "better_supabase"."refund_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_want bigint := (item ->> 'quantity')::bigint;
  v_key text := nullif(item ->> 'requestKey', '');
  v_take bigint;
  v_slice integer := 0;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', refund_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."tenant_id" = refund_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'refund') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'refund'), '[]'::jsonb));
  end if;
  if v_want is not null and v_want <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."value_lots" x where x."wallet_id" = v_wallet."id" and x."paid" = 0
      and x."id" = nullif(item ->> 'lotId', '')::uuid) then
    raise exception 'value that was granted free cannot be refunded' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0 and x."paid" > 0
      and (nullif(item ->> 'lotId', '') is null or x."id" = (item ->> 'lotId')::uuid)
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", coalesce(v_want, v_lot."remaining"));
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'refund', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_want := case when v_want is null then null else v_want - v_take end;
    exit when v_want = 0;
  end loop;
  if v_want is not null and v_want > 0 or cardinality(v_ids) = 0 then
    raise exception 'the wallet holds no paid value to refund, or less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a refund needs a wallet and a quantity above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Gives back what a consume movement took, to the lot it came from. The lot
-- must not have expired or been refunded. Books the release back.
-- @bsb-human-only
create or replace function "better_supabase"."restore_stored_value"(movement_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old "better_supabase"."value_movements"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."value_movements" x where x."id" = restore_stored_value.movement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'stored_value.redeem'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_old."wallet_id" for update;
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_old."lot_id" for update;
  if v_old."kind" <> 'consume' then
    raise exception 'only a consume movement can be restored' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if exists (select 1 from "better_supabase"."value_movements" x where x."restores_id" = v_old."id") then
    raise exception 'the movement was restored already' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if v_lot."status" = 'expired' or v_lot."refunded" > 0 or v_wallet."status" <> 'active' then
    raise exception 'the lot expired or was refunded, or the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  update "better_supabase"."value_lots" x set "remaining" = x."remaining" + v_old."quantity", "released" = x."released" - v_old."revenue_amount",
      "status" = 'active'
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "currency", "balance_after", "reference_type", "reference_id",
    "restores_id", "request_key", "slice", "note", "actor_id")
  values (v_old."tenant_id", v_old."wallet_id", v_old."lot_id", 'restore', v_old."quantity", -v_old."revenue_amount", v_old."currency", 0, v_old."reference_type", v_old."reference_id",
    v_old."id", null, 0, nullif(restore_stored_value.note, ''), auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.restored',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_old."quantity"),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_old."quantity"))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  return jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at");
end;
$$;
revoke execute on function "better_supabase"."restore_stored_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."restore_stored_value"(uuid, text) to authenticated, service_role;

-- Expires every lot whose expiry has passed (as_of, now by default): what is
-- left of it leaves the wallet, and the paid share of it goes to revenue.
-- Returns the lots it expired. A cron job holds manage.
create or replace function "better_supabase"."expire_stored_value"(tenant uuid, as_of timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_id uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', expire_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."tenant_id" = expire_stored_value.tenant and x."status" = 'active' and x."remaining" > 0
      and x."expires_at" <= coalesce(expire_stored_value.as_of, now())
    order by x."expires_at", x."id"
    for update skip locked
  loop
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_lot."remaining", 'expire', null, 0, null, null, null);
    v_out := v_out || jsonb_build_array(jsonb_build_object('lotId', v_lot."id", 'walletId', v_lot."wallet_id", 'movementId', v_id, 'quantity', v_lot."remaining"::text));
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_expire"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using expire_stored_value.tenant;
    end if;
  end;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) to authenticated, service_role;

-- Closes a wallet: it takes no more value and gives none. Nothing may be left
-- in it, so refund or spend the balance first.
create or replace function "better_supabase"."close_value_wallet"(wallet_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = close_value_wallet.wallet_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.manage'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_wallet."status" = 'closed' then
    return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
  end if;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) > 0 then
    raise exception 'the wallet still holds value' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_EMPTY';
  end if;
  update "better_supabase"."value_wallets" x set "status" = 'closed', "updated_at" = now() where x."id" = v_wallet."id" returning * into v_wallet;
  null;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_value_wallet"(uuid, text) from public, anon;
grant execute on function "better_supabase"."close_value_wallet"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_value_wallet"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = get_value_wallet.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_value_wallet"(uuid) from public, anon;
grant execute on function "better_supabase"."get_value_wallet"(uuid) to authenticated, service_role;

-- A gift card by its code, with its balance, for the till or the portal.
-- Spending it needs redeem. An unknown code returns null, whatever the case
-- or the dashes.
create or replace function "better_supabase"."find_gift_card"(tenant uuid, code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', find_gift_card.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."tenant_id" = find_gift_card.tenant
      and x."code_hash" = encode(sha256(convert_to(upper(replace(coalesce(find_gift_card.code, ''), '-', '')), 'utf8')), 'hex');
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."find_gift_card"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_gift_card"(uuid, text) to authenticated, service_role;

-- Wallets, newest first. filters is { kind, unit, status, partyType, partyId
-- (each a value or a list), search, sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_value_wallets"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_value_wallets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_value_wallets.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind', 'unit', 'status') then
      raise exception 'facet is one of kind, unit, status' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text when 'unit' then (x."unit")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_value_lots"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_lots.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'quantity', y."quantity"::text,
      'remaining', y."remaining"::text, 'paid', y."paid"::text, 'fundingCurrency', y."funding_currency", 'released', y."released"::text,
      'refunded', y."refunded"::text, 'expiresAt', y."expires_at", 'status', y."status", 'source', y."source",
      'referenceType', y."reference_type", 'referenceId', y."reference_id", 'note', y."note", 'createdAt', y."created_at") order by y."expires_at" nulls last, y."created_at", y."id") from "better_supabase"."value_lots" y where y."wallet_id" = v_wallet."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_lots"(uuid) from public, anon;
grant execute on function "better_supabase"."list_value_lots"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_value_movements"(wallet_id uuid, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_movements.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.created_at desc, z.id) from (
      select y."id" as id, y."created_at" as created_at, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") as item from "better_supabase"."value_movements" y
      where y."wallet_id" = v_wallet."id"
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_value_movements.max_rows, 100), 1), 1000)
    ) z), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_movements"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_value_movements"(uuid, integer) to authenticated, service_role;

-- What a customer holds: one row per wallet that is not closed, with its
-- balance and the next expiry.
create or replace function "better_supabase"."value_balances"(tenant uuid, party_type text, party_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', value_balances.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('walletId', x."id", 'kind', x."kind", 'unit', x."unit", 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text,
      'nextExpiry', (select min(b."expires_at") from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and b."remaining" > 0 and b."expires_at" > now()))
      order by x."kind", x."unit")
    from "better_supabase"."value_wallets" x
    where x."tenant_id" = value_balances.tenant and x."party_type" = value_balances.party_type and x."party_id" = value_balances.party_id and x."status" <> 'closed'
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."value_balances"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."value_balances"(uuid, text, text) to authenticated, service_role;

-- The liability for stored value that was paid for: per currency, what was
-- paid in, what already went to revenue or back to customers, and what is
-- outstanding. Plus the units outstanding per unit, which an expiry will
-- release. It is the balance of deferred revenue that stored value accounts
-- for.
create or replace function "better_supabase"."stored_value_liability"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', stored_value_liability.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return jsonb_build_object(
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'paid', z.paid::text, 'released', z.released::text, 'refunded', z.refunded::text,
        'outstanding', (z.paid - z.released - z.refunded)::text) order by z.currency)
      from (
        select x."funding_currency" as currency, sum(x."paid") as paid, sum(x."released") as released, sum(x."refunded") as refunded
        from "better_supabase"."value_lots" x where x."tenant_id" = stored_value_liability.tenant and x."paid" > 0 group by x."funding_currency"
      ) z), '[]'::jsonb),
    'units', coalesce((
      select jsonb_agg(jsonb_build_object('unit', z.unit, 'outstanding', z.remaining::text) order by z.unit)
      from (
        select y."unit" as unit, sum(x."remaining") as remaining
        from "better_supabase"."value_lots" x join "better_supabase"."value_wallets" y on y."id" = x."wallet_id"
        where x."tenant_id" = stored_value_liability.tenant and x."status" = 'active' and x."remaining" > 0
        group by y."unit"
      ) z), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."stored_value_liability"(uuid) from public, anon;
grant execute on function "better_supabase"."stored_value_liability"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."value_wallets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_wallets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_wallets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_wallets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_lots" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_lots" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_lots" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_lots" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_movements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_movements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_movements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_movements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."value_wallets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.stored-value.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."issue_stored_value"(tenant uuid, item jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."issue_stored_value"($1, $2) $$;
revoke execute on function "api"."issue_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "api"."issue_stored_value"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."consume_stored_value"(tenant uuid, item jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."consume_stored_value"($1, $2) $$;
revoke execute on function "api"."consume_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "api"."consume_stored_value"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."refund_stored_value"(tenant uuid, item jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."refund_stored_value"($1, $2) $$;
revoke execute on function "api"."refund_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "api"."refund_stored_value"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."restore_stored_value"(movement_id uuid, note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_stored_value"($1, $2) $$;
revoke execute on function "api"."restore_stored_value"(uuid, text) from public, anon;
grant execute on function "api"."restore_stored_value"(uuid, text) to authenticated, service_role;

create or replace function "api"."expire_stored_value"(tenant uuid, as_of timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."expire_stored_value"($1, $2) $$;
revoke execute on function "api"."expire_stored_value"(uuid, timestamptz) from public, anon;
grant execute on function "api"."expire_stored_value"(uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."close_value_wallet"(wallet_id uuid, note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."close_value_wallet"($1, $2) $$;
revoke execute on function "api"."close_value_wallet"(uuid, text) from public, anon;
grant execute on function "api"."close_value_wallet"(uuid, text) to authenticated, service_role;

create or replace function "api"."get_value_wallet"(wallet_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_value_wallet"($1) $$;
revoke execute on function "api"."get_value_wallet"(uuid) from public, anon;
grant execute on function "api"."get_value_wallet"(uuid) to authenticated, service_role;

create or replace function "api"."find_gift_card"(tenant uuid, code text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."find_gift_card"($1, $2) $$;
revoke execute on function "api"."find_gift_card"(uuid, text) from public, anon;
grant execute on function "api"."find_gift_card"(uuid, text) to authenticated, service_role;

create or replace function "api"."list_value_wallets"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_value_wallets"($1, $2) $$;
revoke execute on function "api"."list_value_wallets"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_value_wallets"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_value_lots"(wallet_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_value_lots"($1) $$;
revoke execute on function "api"."list_value_lots"(uuid) from public, anon;
grant execute on function "api"."list_value_lots"(uuid) to authenticated, service_role;

create or replace function "api"."list_value_movements"(wallet_id uuid, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_value_movements"($1, $2) $$;
revoke execute on function "api"."list_value_movements"(uuid, integer) from public, anon;
grant execute on function "api"."list_value_movements"(uuid, integer) to authenticated, service_role;

create or replace function "api"."value_balances"(tenant uuid, party_type text, party_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."value_balances"($1, $2, $3) $$;
revoke execute on function "api"."value_balances"(uuid, text, text) from public, anon;
grant execute on function "api"."value_balances"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."stored_value_liability"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."stored_value_liability"($1) $$;
revoke execute on function "api"."stored_value_liability"(uuid) from public, anon;
grant execute on function "api"."stored_value_liability"(uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block-data stored-value
-- @bsb-hash sha256:23400a55930bbff0caf06b7caf294847a2b71d7db60aa63b4fb7e55ba32471aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('stored-value', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block stored-value@1 managed
-- @bsb-hash sha256:3f197102bda5ef0fe7f0441e8c0e2c901b4cde889a7b8606a6ef8c6371be021f
-- Stored value for a tenant's own customers: store credit, prepaid packs of units such as lessons or hours, and gift cards redeemed by code, as lots with an expiry spent earliest expiry first, with balances, refunds, restores, an expiry job, ledger postings for every movement and a deferred revenue liability that releases to revenue as paid value is used or expires.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Stored value for a tenant's own customers: store credit, prepaid packs of
-- units (lessons, hours, visits) and gift cards, as lots with an expiry that
-- are spent earliest expiry first. Every movement posts on the ledger, and
-- value that was paid for is a deferred revenue liability that releases to
-- revenue as it is used or expires.

-- A balance a customer holds: store credit or a gift card in a currency, or a
-- prepaid pack in a currency or a unit such as lesson or hour. Credits and
-- packs belong to a party, one wallet per party, kind and unit. A gift card
-- stands alone: it keeps the hash of its code and the last four characters,
-- never the code. The balance lives in the lots; the ledger mirrors it on
-- one account per wallet.
-- better_supabase.value_wallets is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."value_wallets" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."value_wallets" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."value_wallets" add column if not exists "party_type" text;
alter table "better_supabase"."value_wallets" add column if not exists "party_id" text;
alter table "better_supabase"."value_wallets" add column if not exists "kind" text constraint bsb_value_wallets_kind_check check ("kind" in ('credit', 'pack', 'gift_card'));
alter table "better_supabase"."value_wallets" add column if not exists "unit" text constraint bsb_value_wallets_unit_check check ("unit" ~ '^[A-Z]{3}$' or "unit" ~ '^[a-z][a-z0-9_.-]{0,40}$');
alter table "better_supabase"."value_wallets" add column if not exists "name" text constraint bsb_value_wallets_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."value_wallets" add column if not exists "status" text not null default 'active' constraint bsb_value_wallets_status_check check ("status" in ('active', 'closed'));
alter table "better_supabase"."value_wallets" add column if not exists "code_hash" text;
alter table "better_supabase"."value_wallets" add column if not exists "code_hint" text;
alter table "better_supabase"."value_wallets" add column if not exists "metadata" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."value_wallets" add column if not exists "created_by" uuid;
alter table "better_supabase"."value_wallets" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."value_wallets" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "value_wallets_id_idx" on "better_supabase"."value_wallets" ("id");
create unique index if not exists "value_wallets_party_key" on "better_supabase"."value_wallets" ("tenant_id", "kind", "unit", "party_type", "party_id") where "kind" <> 'gift_card';
create unique index if not exists "value_wallets_code_key" on "better_supabase"."value_wallets" ("tenant_id", "code_hash") where "code_hash" is not null;
create index if not exists "value_wallets_party_idx" on "better_supabase"."value_wallets" ("tenant_id", "party_type", "party_id");
alter table "better_supabase"."value_wallets" enable row level security;
grant select on "better_supabase"."value_wallets" to authenticated;
grant all on "better_supabase"."value_wallets" to service_role;
create policy bsb_value_wallets_select on "better_supabase"."value_wallets"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- One issue of value into a wallet. quantity is minor units for money and
-- whole units for a pack. paid is what the customer paid for it, in
-- funding_currency: it is the liability the lot stands for, and released and
-- refunded add up to it as the lot is used, expires or is refunded. Lots are
-- spent earliest expiry first.
-- better_supabase.value_lots is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."value_lots" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."value_lots" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."value_lots" add column if not exists "wallet_id" uuid;
alter table "better_supabase"."value_lots" add column if not exists "quantity" bigint constraint bsb_value_lots_quantity_check check ("quantity" > 0);
alter table "better_supabase"."value_lots" add column if not exists "remaining" bigint constraint bsb_value_lots_remaining_check check ("remaining" >= 0);
alter table "better_supabase"."value_lots" add column if not exists "paid" bigint not null default 0 constraint bsb_value_lots_paid_check check ("paid" >= 0);
alter table "better_supabase"."value_lots" add column if not exists "funding_currency" char(3) constraint bsb_value_lots_funding_currency_check check ("funding_currency" is null or "funding_currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."value_lots" add column if not exists "released" bigint not null default 0 constraint bsb_value_lots_released_check check ("released" >= 0);
alter table "better_supabase"."value_lots" add column if not exists "refunded" bigint not null default 0 constraint bsb_value_lots_refunded_check check ("refunded" >= 0);
alter table "better_supabase"."value_lots" add column if not exists "expires_at" timestamptz;
alter table "better_supabase"."value_lots" add column if not exists "status" text not null default 'active' constraint bsb_value_lots_status_check check ("status" in ('active', 'exhausted', 'expired'));
alter table "better_supabase"."value_lots" add column if not exists "source" text not null default 'grant' constraint bsb_value_lots_source_check check ("source" in ('purchase', 'grant', 'adjustment', 'migration'));
alter table "better_supabase"."value_lots" add column if not exists "reference_type" text constraint bsb_value_lots_reference_type_check check ("reference_type" is null or length("reference_type") <= 100);
alter table "better_supabase"."value_lots" add column if not exists "reference_id" text constraint bsb_value_lots_reference_id_check check ("reference_id" is null or length("reference_id") <= 200);
alter table "better_supabase"."value_lots" add column if not exists "note" text constraint bsb_value_lots_note_check check ("note" is null or length("note") <= 2000);
alter table "better_supabase"."value_lots" add column if not exists "created_by" uuid;
alter table "better_supabase"."value_lots" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "value_lots_id_idx" on "better_supabase"."value_lots" ("id");
create index if not exists "value_lots_spend_idx" on "better_supabase"."value_lots" ("wallet_id", "expires_at") where "status" = 'active' and "remaining" > 0;
create index if not exists "value_lots_wallet_idx" on "better_supabase"."value_lots" ("tenant_id", "wallet_id");
create index if not exists "value_lots_expiry_idx" on "better_supabase"."value_lots" ("tenant_id", "expires_at") where "status" = 'active' and "remaining" > 0 and "expires_at" is not null;
alter table "better_supabase"."value_lots" enable row level security;
grant select on "better_supabase"."value_lots" to authenticated;
grant all on "better_supabase"."value_lots" to service_role;
create policy bsb_value_lots_select on "better_supabase"."value_lots"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- The append-only history of a wallet. kind is issue, consume, expire, refund
-- or restore (which undoes a consume). revenue_amount is the paid share that
-- went to revenue (negative on a restore), refund_amount the paid share paid
-- back. request_key and slice make a repeated request return the first
-- result: one request that spans several lots writes one movement per lot.
-- better_supabase.value_movements is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."value_movements" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."value_movements" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."value_movements" add column if not exists "wallet_id" uuid;
alter table "better_supabase"."value_movements" add column if not exists "lot_id" uuid;
alter table "better_supabase"."value_movements" add column if not exists "kind" text constraint bsb_value_movements_kind_check check ("kind" in ('issue', 'consume', 'expire', 'refund', 'restore'));
alter table "better_supabase"."value_movements" add column if not exists "quantity" bigint constraint bsb_value_movements_quantity_check check ("quantity" > 0);
alter table "better_supabase"."value_movements" add column if not exists "revenue_amount" bigint not null default 0;
alter table "better_supabase"."value_movements" add column if not exists "refund_amount" bigint not null default 0 constraint bsb_value_movements_refund_amount_check check ("refund_amount" >= 0);
alter table "better_supabase"."value_movements" add column if not exists "currency" char(3);
alter table "better_supabase"."value_movements" add column if not exists "balance_after" bigint not null default 0;
alter table "better_supabase"."value_movements" add column if not exists "reference_type" text constraint bsb_value_movements_reference_type_check check ("reference_type" is null or length("reference_type") <= 100);
alter table "better_supabase"."value_movements" add column if not exists "reference_id" text constraint bsb_value_movements_reference_id_check check ("reference_id" is null or length("reference_id") <= 200);
alter table "better_supabase"."value_movements" add column if not exists "restores_id" uuid;
alter table "better_supabase"."value_movements" add column if not exists "request_key" text constraint bsb_value_movements_request_key_check check ("request_key" is null or length("request_key") <= 200);
alter table "better_supabase"."value_movements" add column if not exists "slice" integer not null default 0;
alter table "better_supabase"."value_movements" add column if not exists "note" text constraint bsb_value_movements_note_check check ("note" is null or length("note") <= 2000);
alter table "better_supabase"."value_movements" add column if not exists "ledger_transaction_id" uuid;
alter table "better_supabase"."value_movements" add column if not exists "actor_id" uuid;
alter table "better_supabase"."value_movements" add column if not exists "created_at" timestamptz not null default clock_timestamp();
create index if not exists "value_movements_id_idx" on "better_supabase"."value_movements" ("id");
create unique index if not exists "value_movements_request_key" on "better_supabase"."value_movements" ("tenant_id", "kind", "request_key", "slice") where "request_key" is not null;
create unique index if not exists "value_movements_restore_key" on "better_supabase"."value_movements" ("restores_id") where "restores_id" is not null;
create index if not exists "value_movements_wallet_idx" on "better_supabase"."value_movements" ("tenant_id", "wallet_id", "created_at" desc);
create index if not exists "value_movements_lot_idx" on "better_supabase"."value_movements" ("tenant_id", "lot_id") where "lot_id" is not null;
alter table "better_supabase"."value_movements" enable row level security;
grant select on "better_supabase"."value_movements" to authenticated;
grant all on "better_supabase"."value_movements" to service_role;
create policy bsb_value_movements_select on "better_supabase"."value_movements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- Finds or opens the wallet an item names and returns { walletId, code }. A
-- gift card is always opened new, with a random code that only this call can
-- show: the table keeps its hash and its last four characters. Credits and
-- packs belong to a party, one wallet per party, kind and unit. Internal.
create or replace function "better_supabase"."value_wallet_for"(tenant uuid, item jsonb, fields jsonb default null)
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
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_code text;
begin
  if nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."id" = (item ->> 'walletId')::uuid and x."tenant_id" = value_wallet_for.tenant for update;
    if not found then
      raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
    end if;
    return jsonb_build_object('walletId', v_wallet."id", 'code', null);
  end if;
  if v_kind is null or v_kind not in ('credit', 'pack', 'gift_card') or v_unit is null
    or not (v_unit ~ '^[A-Z]{3}$' or (v_kind = 'pack' and v_unit ~ '^[a-z][a-z0-9_.-]{0,40}$')) then
    raise exception 'a wallet is a credit or gift card in a currency (EUR), or a pack in a currency or a unit key (lesson)' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_type is not null and not false then
    raise exception 'the customer is unknown or not in this organization' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' and v_type is null then
    raise exception 'a credit or pack belongs to a customer' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = value_wallet_for.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = v_type and x."party_id" = v_id for update;
    if found then
      return jsonb_build_object('walletId', v_wallet."id", 'code', null);
    end if;
  else
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  end if;
  insert into "better_supabase"."value_wallets" ("tenant_id", "party_type", "party_id", "kind", "unit", "name", "code_hash", "code_hint", "metadata", "created_by")
  values (value_wallet_for.tenant, v_type, v_id, v_kind, v_unit, coalesce(nullif(trim(item ->> 'name'), ''), left(initcap(replace(v_kind, '_', ' ')) || ' ' || v_unit, 200)),
    case when v_code is null then null else encode(sha256(convert_to(v_code, 'utf8')), 'hex') end,
    case when v_code is null then null else right(v_code, 4) end,
    coalesce(item -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_wallet;
  null;
  return jsonb_build_object('walletId', v_wallet."id", 'code', case when v_code is null then null else substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4) end);
end;
$$;
revoke execute on function "better_supabase"."value_wallet_for"(uuid, jsonb, jsonb) from public, anon, authenticated;

-- Takes quantity out of one lot, as a consume, an expiry or a refund, and
-- returns the movement. The paid share of what leaves is the lot's paid
-- amount times the units removed so far over its quantity, rounded down and
-- differenced, so the shares add up to exactly what was paid. Internal.
create or replace function "better_supabase"."value_lot_remove"(lot_id uuid, take bigint, kind text, request_key text, slice integer, reference_type text, reference_id text, note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_before bigint;
  v_portion bigint;
  v_left bigint;
  v_entry uuid;
begin
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = value_lot_remove.lot_id for update;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_lot."wallet_id";
  v_before := v_lot."quantity" - v_lot."remaining";
  v_portion := (floor(v_lot."paid"::numeric * (v_before + value_lot_remove.take) / v_lot."quantity")
    - floor(v_lot."paid"::numeric * v_before / v_lot."quantity"))::bigint;
  v_left := v_lot."remaining" - value_lot_remove.take;
  update "better_supabase"."value_lots" x set "remaining" = v_left,
      "released" = x."released" + case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
      "refunded" = x."refunded" + case when value_lot_remove.kind = 'refund' then v_portion else 0 end,
      "status" = case when v_left > 0 then x."status" when value_lot_remove.kind = 'expire' then 'expired' else 'exhausted' end
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "refund_amount", "currency", "balance_after",
    "reference_type", "reference_id", "request_key", "slice", "note", "actor_id")
  values (v_lot."tenant_id", v_lot."wallet_id", v_lot."id", value_lot_remove.kind, value_lot_remove.take,
    case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
    case when value_lot_remove.kind = 'refund' then v_portion else 0 end, v_lot."funding_currency", 0,
    value_lot_remove.reference_type, value_lot_remove.reference_id, value_lot_remove.request_key, value_lot_remove.slice, value_lot_remove.note, auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_move."wallet_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.removed',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', -value_lot_remove.take),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(-value_lot_remove.take))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  
  if value_lot_remove.kind = 'consume' then
    null;
  elsif value_lot_remove.kind = 'expire' then
    null;
  else
    null;
  end if;
  return v_move."id";
end;
$$;
revoke execute on function "better_supabase"."value_lot_remove"(uuid, bigint, text, text, integer, text, text, text) from public, anon, authenticated;

-- Issues stored value into a wallet: a new lot, with an optional expiry and
-- the money paid for it. item: { walletId } or { partyType, partyId, kind,
-- unit }, or { kind: 'gift_card', unit } for a new card; quantity (minor
-- units for money, whole units for a pack), expiresAt, paid and fundingCurrency
-- (what the customer paid, in minor units, which books to deferred revenue),
-- source (purchase, grant, adjustment, migration), referenceType, referenceId,
-- requestKey (a repeat returns the first result), note, name, metadata. A new
-- gift card's code is in the result once and never again.
-- @bsb-human-only
create or replace function "better_supabase"."issue_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_found jsonb;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_qty bigint := (item ->> 'quantity')::bigint;
  v_paid bigint := coalesce((item ->> 'paid')::bigint, 0);
  v_currency text := upper(nullif(item ->> 'fundingCurrency', ''));
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_key text := nullif(item ->> 'requestKey', '');
  v_source text;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', issue_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_key is not null then
    select x.* into v_move from "better_supabase"."value_movements" x
      where x."tenant_id" = issue_stored_value.tenant and x."request_key" = v_key and x."kind" = 'issue';
    if found then
      select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_move."wallet_id";
      select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_move."lot_id";
      return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', null);
    end if;
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_paid < 0 then
    raise exception 'paid must be zero or more' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_issue"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using issue_stored_value.tenant, v_qty;
    end if;
  end;
  v_found := "better_supabase"."value_wallet_for"(issue_stored_value.tenant, item);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = (v_found ->> 'walletId')::uuid for update;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  if v_paid > 0 and v_currency is null then
    v_currency := case when v_wallet."unit" ~ '^[A-Z]{3}$' then v_wallet."unit" end;
  end if;
  if v_paid > 0 and v_currency is null then
    raise exception 'paid on a pack in units needs fundingCurrency' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_expires is null and v_wallet."kind" = 'gift_card' and 0 > 0 then
    v_expires := now() + make_interval(days => 0);
  end if;
  v_source := coalesce(nullif(item ->> 'source', ''), case when v_paid > 0 then 'purchase' else 'grant' end);
  insert into "better_supabase"."value_lots" ("tenant_id", "wallet_id", "quantity", "remaining", "paid", "funding_currency", "expires_at", "source",
    "reference_type", "reference_id", "note", "created_by")
  values (v_wallet."tenant_id", v_wallet."id", v_qty, v_qty, v_paid, case when v_paid > 0 then v_currency end, v_expires, v_source,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''), auth.uid())
  returning * into v_lot;
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "currency", "balance_after", "reference_type", "reference_id",
    "request_key", "slice", "note", "actor_id")
  values (v_wallet."tenant_id", v_wallet."id", v_lot."id", 'issue', v_qty, v_lot."funding_currency", 0, v_lot."reference_type", v_lot."reference_id",
    v_key, 0, v_lot."note", auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.issued',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_qty),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_qty))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_issue"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_move."id";
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."tenant_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', v_found ->> 'code');
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'stored value needs a quantity above zero, a paid amount of zero or more, valid dates and a valid wallet' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Spends quantity from a wallet, earliest expiry first. item: { walletId } or
-- { code } (a gift card) or { partyType, partyId, kind, unit }; quantity;
-- referenceType and referenceId (the booking or invoice it pays for);
-- requestKey (a repeat returns the first result); note. Fails with
-- STORED_VALUE_INSUFFICIENT when the usable balance is short, and uses
-- nothing then. A lot that is past its expiry is not spent.
-- @bsb-human-only
create or replace function "better_supabase"."consume_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', consume_stored_value.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if nullif(item ->> 'code', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant
        and x."code_hash" = encode(sha256(convert_to(upper(replace(item ->> 'code', '-', '')), 'utf8')), 'hex') for update;
  elsif nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  else
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."tenant_id" = consume_stored_value.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = item ->> 'partyType' and x."party_id" = item ->> 'partyId' for update;
  end if;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'consume') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'consume'), '[]'::jsonb));
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_consume"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using v_wallet."id", v_qty;
    end if;
  end;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) < v_qty then
    raise exception 'the wallet holds less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_INSUFFICIENT';
  end if;
  v_left := v_qty;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", v_left);
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'consume', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'stored value needs a quantity above zero and valid ids' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Takes unused paid value back. item: { walletId } with lotId (one lot) or
-- without (every lot that was paid for), quantity (default all that remains),
-- requestKey, note. Free value is not refundable. The paid share of what is
-- refunded is returned in refundAmount and books as deferred revenue against
-- bank.
-- @bsb-human-only
create or replace function "better_supabase"."refund_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_want bigint := (item ->> 'quantity')::bigint;
  v_key text := nullif(item ->> 'requestKey', '');
  v_take bigint;
  v_slice integer := 0;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', refund_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."tenant_id" = refund_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."tenant_id" = v_wallet."tenant_id" and x."request_key" = v_key and x."kind" = 'refund') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."tenant_id" = v_wallet."tenant_id" and y."request_key" = v_key and y."kind" = 'refund'), '[]'::jsonb));
  end if;
  if v_want is not null and v_want <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."value_lots" x where x."wallet_id" = v_wallet."id" and x."paid" = 0
      and x."id" = nullif(item ->> 'lotId', '')::uuid) then
    raise exception 'value that was granted free cannot be refunded' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0 and x."paid" > 0
      and (nullif(item ->> 'lotId', '') is null or x."id" = (item ->> 'lotId')::uuid)
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", coalesce(v_want, v_lot."remaining"));
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'refund', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_want := case when v_want is null then null else v_want - v_take end;
    exit when v_want = 0;
  end loop;
  if v_want is not null and v_want > 0 or cardinality(v_ids) = 0 then
    raise exception 'the wallet holds no paid value to refund, or less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a refund needs a wallet and a quantity above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Gives back what a consume movement took, to the lot it came from. The lot
-- must not have expired or been refunded. Books the release back.
-- @bsb-human-only
create or replace function "better_supabase"."restore_stored_value"(movement_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old "better_supabase"."value_movements"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."value_movements" x where x."id" = restore_stored_value.movement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'stored_value.redeem'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_old."wallet_id" for update;
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_old."lot_id" for update;
  if v_old."kind" <> 'consume' then
    raise exception 'only a consume movement can be restored' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if exists (select 1 from "better_supabase"."value_movements" x where x."restores_id" = v_old."id") then
    raise exception 'the movement was restored already' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if v_lot."status" = 'expired' or v_lot."refunded" > 0 or v_wallet."status" <> 'active' then
    raise exception 'the lot expired or was refunded, or the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  update "better_supabase"."value_lots" x set "remaining" = x."remaining" + v_old."quantity", "released" = x."released" - v_old."revenue_amount",
      "status" = 'active'
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("tenant_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "currency", "balance_after", "reference_type", "reference_id",
    "restores_id", "request_key", "slice", "note", "actor_id")
  values (v_old."tenant_id", v_old."wallet_id", v_old."lot_id", 'restore', v_old."quantity", -v_old."revenue_amount", v_old."currency", 0, v_old."reference_type", v_old."reference_id",
    v_old."id", null, 0, nullif(restore_stored_value.note, ''), auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."tenant_id", 'stored_value.restored',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_old."quantity"),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."tenant_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_old."quantity"))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  return jsonb_build_object('id', v_move."id", 'organizationId', v_move."tenant_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at");
end;
$$;
revoke execute on function "better_supabase"."restore_stored_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."restore_stored_value"(uuid, text) to authenticated, service_role;

-- Expires every lot whose expiry has passed (as_of, now by default): what is
-- left of it leaves the wallet, and the paid share of it goes to revenue.
-- Returns the lots it expired. A cron job holds manage.
create or replace function "better_supabase"."expire_stored_value"(tenant uuid, as_of timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_id uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', expire_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."tenant_id" = expire_stored_value.tenant and x."status" = 'active' and x."remaining" > 0
      and x."expires_at" <= coalesce(expire_stored_value.as_of, now())
    order by x."expires_at", x."id"
    for update skip locked
  loop
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_lot."remaining", 'expire', null, 0, null, null, null);
    v_out := v_out || jsonb_build_array(jsonb_build_object('lotId', v_lot."id", 'walletId', v_lot."wallet_id", 'movementId', v_id, 'quantity', v_lot."remaining"::text));
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_expire"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using expire_stored_value.tenant;
    end if;
  end;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) to authenticated, service_role;

-- Closes a wallet: it takes no more value and gives none. Nothing may be left
-- in it, so refund or spend the balance first.
create or replace function "better_supabase"."close_value_wallet"(wallet_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = close_value_wallet.wallet_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.manage'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_wallet."status" = 'closed' then
    return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
  end if;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) > 0 then
    raise exception 'the wallet still holds value' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_EMPTY';
  end if;
  update "better_supabase"."value_wallets" x set "status" = 'closed', "updated_at" = now() where x."id" = v_wallet."id" returning * into v_wallet;
  null;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_value_wallet"(uuid, text) from public, anon;
grant execute on function "better_supabase"."close_value_wallet"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_value_wallet"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = get_value_wallet.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_value_wallet"(uuid) from public, anon;
grant execute on function "better_supabase"."get_value_wallet"(uuid) to authenticated, service_role;

-- A gift card by its code, with its balance, for the till or the portal.
-- Spending it needs redeem. An unknown code returns null, whatever the case
-- or the dashes.
create or replace function "better_supabase"."find_gift_card"(tenant uuid, code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', find_gift_card.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."tenant_id" = find_gift_card.tenant
      and x."code_hash" = encode(sha256(convert_to(upper(replace(coalesce(find_gift_card.code, ''), '-', '')), 'utf8')), 'hex');
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."tenant_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."find_gift_card"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_gift_card"(uuid, text) to authenticated, service_role;

-- Wallets, newest first. filters is { kind, unit, status, partyType, partyId
-- (each a value or a list), search, sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_value_wallets"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_value_wallets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_value_wallets.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind', 'unit', 'status') then
      raise exception 'facet is one of kind, unit, status' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text when 'unit' then (x."unit")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."tenant_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_value_lots"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_lots.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'quantity', y."quantity"::text,
      'remaining', y."remaining"::text, 'paid', y."paid"::text, 'fundingCurrency', y."funding_currency", 'released', y."released"::text,
      'refunded', y."refunded"::text, 'expiresAt', y."expires_at", 'status', y."status", 'source', y."source",
      'referenceType', y."reference_type", 'referenceId', y."reference_id", 'note', y."note", 'createdAt', y."created_at") order by y."expires_at" nulls last, y."created_at", y."id") from "better_supabase"."value_lots" y where y."wallet_id" = v_wallet."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_lots"(uuid) from public, anon;
grant execute on function "better_supabase"."list_value_lots"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_value_movements"(wallet_id uuid, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_movements.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."tenant_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.created_at desc, z.id) from (
      select y."id" as id, y."created_at" as created_at, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") as item from "better_supabase"."value_movements" y
      where y."wallet_id" = v_wallet."id"
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_value_movements.max_rows, 100), 1), 1000)
    ) z), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_movements"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_value_movements"(uuid, integer) to authenticated, service_role;

-- What a customer holds: one row per wallet that is not closed, with its
-- balance and the next expiry.
create or replace function "better_supabase"."value_balances"(tenant uuid, party_type text, party_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', value_balances.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('walletId', x."id", 'kind', x."kind", 'unit', x."unit", 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text,
      'nextExpiry', (select min(b."expires_at") from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and b."remaining" > 0 and b."expires_at" > now()))
      order by x."kind", x."unit")
    from "better_supabase"."value_wallets" x
    where x."tenant_id" = value_balances.tenant and x."party_type" = value_balances.party_type and x."party_id" = value_balances.party_id and x."status" <> 'closed'
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."value_balances"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."value_balances"(uuid, text, text) to authenticated, service_role;

-- The liability for stored value that was paid for: per currency, what was
-- paid in, what already went to revenue or back to customers, and what is
-- outstanding. Plus the units outstanding per unit, which an expiry will
-- release. It is the balance of deferred revenue that stored value accounts
-- for.
create or replace function "better_supabase"."stored_value_liability"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', stored_value_liability.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return jsonb_build_object(
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'paid', z.paid::text, 'released', z.released::text, 'refunded', z.refunded::text,
        'outstanding', (z.paid - z.released - z.refunded)::text) order by z.currency)
      from (
        select x."funding_currency" as currency, sum(x."paid") as paid, sum(x."released") as released, sum(x."refunded") as refunded
        from "better_supabase"."value_lots" x where x."tenant_id" = stored_value_liability.tenant and x."paid" > 0 group by x."funding_currency"
      ) z), '[]'::jsonb),
    'units', coalesce((
      select jsonb_agg(jsonb_build_object('unit', z.unit, 'outstanding', z.remaining::text) order by z.unit)
      from (
        select y."unit" as unit, sum(x."remaining") as remaining
        from "better_supabase"."value_lots" x join "better_supabase"."value_wallets" y on y."id" = x."wallet_id"
        where x."tenant_id" = stored_value_liability.tenant and x."status" = 'active' and x."remaining" > 0
        group by y."unit"
      ) z), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."stored_value_liability"(uuid) from public, anon;
grant execute on function "better_supabase"."stored_value_liability"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."value_wallets" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_wallets" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_wallets" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_wallets" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_lots" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_lots" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_lots" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_lots" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_movements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_movements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_movements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_movements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."value_wallets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block-data stored-value
-- @bsb-hash sha256:23400a55930bbff0caf06b7caf294847a2b71d7db60aa63b4fb7e55ba32471aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('stored-value', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block stored-value@1 managed
-- @bsb-hash sha256:96e037bdca8f3dbb4b75f5e5770e49b75affeefad3a29ec4b77594e85ba9adff
-- Stored value for a tenant's own customers: store credit, prepaid packs of units such as lessons or hours, and gift cards redeemed by code, as lots with an expiry spent earliest expiry first, with balances, refunds, restores, an expiry job, ledger postings for every movement and a deferred revenue liability that releases to revenue as paid value is used or expires.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Stored value for a tenant's own customers: store credit, prepaid packs of
-- units (lessons, hours, visits) and gift cards, as lots with an expiry that
-- are spent earliest expiry first. Every movement posts on the ledger, and
-- value that was paid for is a deferred revenue liability that releases to
-- revenue as it is used or expires.

-- A balance a customer holds: store credit or a gift card in a currency, or a
-- prepaid pack in a currency or a unit such as lesson or hour. Credits and
-- packs belong to a party, one wallet per party, kind and unit. A gift card
-- stands alone: it keeps the hash of its code and the last four characters,
-- never the code. The balance lives in the lots; the ledger mirrors it on
-- one account per wallet.
create table "better_supabase"."value_wallets" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "party_type" text,
  "party_id" text,
  "kind" text not null constraint bsb_value_wallets_kind_check check ("kind" in ('credit', 'pack', 'gift_card')),
  -- A currency (EUR, minor units) or, for a pack, a lowercase unit key (lesson).
  "unit" text not null constraint bsb_value_wallets_unit_check check ("unit" ~ '^[A-Z]{3}$' or "unit" ~ '^[a-z][a-z0-9_.-]{0,40}$'),
  "name" text not null constraint bsb_value_wallets_name_check check (length("name") >= 1 and length("name") <= 200),
  "status" text not null default 'active' constraint bsb_value_wallets_status_check check ("status" in ('active', 'closed')),
  "code_hash" text,
  "code_hint" text,
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "id"),
  constraint bsb_value_wallets_check check (("party_type" is null) = ("party_id" is null)),
  constraint bsb_value_wallets_check1 check ("kind" = 'gift_card' or "party_type" is not null),
  constraint bsb_value_wallets_check2 check (("kind" = 'gift_card') = ("code_hash" is not null)),
  constraint bsb_value_wallets_check3 check ("kind" = 'pack' or "unit" ~ '^[A-Z]{3}$')
);
create unique index "value_wallets_party_key" on "better_supabase"."value_wallets" ("org_id", "kind", "unit", "party_type", "party_id") where "kind" <> 'gift_card';
create unique index "value_wallets_code_key" on "better_supabase"."value_wallets" ("org_id", "code_hash") where "code_hash" is not null;
create index "value_wallets_party_idx" on "better_supabase"."value_wallets" ("org_id", "party_type", "party_id");
alter table "better_supabase"."value_wallets" enable row level security;
revoke all on "better_supabase"."value_wallets" from public, anon, authenticated;
grant select on "better_supabase"."value_wallets" to authenticated;
grant all on "better_supabase"."value_wallets" to service_role;
create policy bsb_value_wallets_read on "better_supabase"."value_wallets"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- One issue of value into a wallet. quantity is minor units for money and
-- whole units for a pack. paid is what the customer paid for it, in
-- funding_currency: it is the liability the lot stands for, and released and
-- refunded add up to it as the lot is used, expires or is refunded. Lots are
-- spent earliest expiry first.
create table "better_supabase"."value_lots" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "wallet_id" uuid not null,
  "quantity" bigint not null constraint bsb_value_lots_quantity_check check ("quantity" > 0),
  "remaining" bigint not null constraint bsb_value_lots_remaining_check check ("remaining" >= 0),
  "paid" bigint not null default 0 constraint bsb_value_lots_paid_check check ("paid" >= 0),
  "funding_currency" char(3) constraint bsb_value_lots_funding_currency_check check ("funding_currency" is null or "funding_currency" ~ '^[A-Z]{3}$'),
  "released" bigint not null default 0 constraint bsb_value_lots_released_check check ("released" >= 0),
  "refunded" bigint not null default 0 constraint bsb_value_lots_refunded_check check ("refunded" >= 0),
  "expires_at" timestamptz,
  "status" text not null default 'active' constraint bsb_value_lots_status_check check ("status" in ('active', 'exhausted', 'expired')),
  "source" text not null default 'grant' constraint bsb_value_lots_source_check check ("source" in ('purchase', 'grant', 'adjustment', 'migration')),
  "reference_type" text constraint bsb_value_lots_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_lots_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "note" text constraint bsb_value_lots_note_check check ("note" is null or length("note") <= 2000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("org_id", "wallet_id") references "better_supabase"."value_wallets" ("org_id", "id") on delete cascade,
  unique ("org_id", "id"),
  constraint bsb_value_lots_check check ("remaining" <= "quantity"),
  constraint bsb_value_lots_check1 check ("paid" = 0 or "funding_currency" is not null),
  constraint bsb_value_lots_check2 check ("released" + "refunded" <= "paid")
);
create index "value_lots_spend_idx" on "better_supabase"."value_lots" ("wallet_id", "expires_at") where "status" = 'active' and "remaining" > 0;
create index "value_lots_wallet_idx" on "better_supabase"."value_lots" ("org_id", "wallet_id");
create index "value_lots_expiry_idx" on "better_supabase"."value_lots" ("org_id", "expires_at") where "status" = 'active' and "remaining" > 0 and "expires_at" is not null;
alter table "better_supabase"."value_lots" enable row level security;
revoke all on "better_supabase"."value_lots" from public, anon, authenticated;
grant select on "better_supabase"."value_lots" to authenticated;
grant all on "better_supabase"."value_lots" to service_role;
create policy bsb_value_lots_read on "better_supabase"."value_lots"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- The append-only history of a wallet. kind is issue, consume, expire, refund
-- or restore (which undoes a consume). revenue_amount is the paid share that
-- went to revenue (negative on a restore), refund_amount the paid share paid
-- back. request_key and slice make a repeated request return the first
-- result: one request that spans several lots writes one movement per lot.
create table "better_supabase"."value_movements" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "wallet_id" uuid not null,
  "lot_id" uuid,
  "kind" text not null constraint bsb_value_movements_kind_check check ("kind" in ('issue', 'consume', 'expire', 'refund', 'restore')),
  "quantity" bigint not null constraint bsb_value_movements_quantity_check check ("quantity" > 0),
  "revenue_amount" bigint not null default 0,
  "refund_amount" bigint not null default 0 constraint bsb_value_movements_refund_amount_check check ("refund_amount" >= 0),
  "currency" char(3),
  "balance_after" bigint not null default 0,
  "reference_type" text constraint bsb_value_movements_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_value_movements_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "restores_id" uuid,
  "request_key" text constraint bsb_value_movements_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "slice" integer not null default 0,
  "note" text constraint bsb_value_movements_note_check check ("note" is null or length("note") <= 2000),
  "ledger_transaction_id" uuid,
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp(),
  foreign key ("org_id", "wallet_id") references "better_supabase"."value_wallets" ("org_id", "id") on delete cascade,
  foreign key ("org_id", "lot_id") references "better_supabase"."value_lots" ("org_id", "id") on delete cascade,
  foreign key ("restores_id") references "better_supabase"."value_movements" ("id") on delete restrict
);
create unique index "value_movements_request_key" on "better_supabase"."value_movements" ("org_id", "kind", "request_key", "slice") where "request_key" is not null;
create unique index "value_movements_restore_key" on "better_supabase"."value_movements" ("restores_id") where "restores_id" is not null;
create index "value_movements_wallet_idx" on "better_supabase"."value_movements" ("org_id", "wallet_id", "created_at" desc);
create index "value_movements_lot_idx" on "better_supabase"."value_movements" ("org_id", "lot_id") where "lot_id" is not null;
alter table "better_supabase"."value_movements" enable row level security;
revoke all on "better_supabase"."value_movements" from public, anon, authenticated;
grant select on "better_supabase"."value_movements" to authenticated;
grant all on "better_supabase"."value_movements" to service_role;
create policy bsb_value_movements_read on "better_supabase"."value_movements"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))));

-- Finds or opens the wallet an item names and returns { walletId, code }. A
-- gift card is always opened new, with a random code that only this call can
-- show: the table keeps its hash and its last four characters. Credits and
-- packs belong to a party, one wallet per party, kind and unit. Internal.
create or replace function "better_supabase"."value_wallet_for"(tenant uuid, item jsonb, fields jsonb default null)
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
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_code text;
begin
  if nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."id" = (item ->> 'walletId')::uuid and x."org_id" = value_wallet_for.tenant for update;
    if not found then
      raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
    end if;
    return jsonb_build_object('walletId', v_wallet."id", 'code', null);
  end if;
  if v_kind is null or v_kind not in ('credit', 'pack', 'gift_card') or v_unit is null
    or not (v_unit ~ '^[A-Z]{3}$' or (v_kind = 'pack' and v_unit ~ '^[a-z][a-z0-9_.-]{0,40}$')) then
    raise exception 'a wallet is a credit or gift card in a currency (EUR), or a pack in a currency or a unit key (lesson)' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_type is not null and not false then
    raise exception 'the customer is unknown or not in this organization' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' and v_type is null then
    raise exception 'a credit or pack belongs to a customer' using errcode = '22023', hint = 'STORED_VALUE_PARTY_INVALID';
  end if;
  if v_kind <> 'gift_card' then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."org_id" = value_wallet_for.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = v_type and x."party_id" = v_id for update;
    if found then
      return jsonb_build_object('walletId', v_wallet."id", 'code', null);
    end if;
  else
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  end if;
  insert into "better_supabase"."value_wallets" ("org_id", "party_type", "party_id", "kind", "unit", "name", "code_hash", "code_hint", "metadata", "created_by")
  values (value_wallet_for.tenant, v_type, v_id, v_kind, v_unit, coalesce(nullif(trim(item ->> 'name'), ''), left(initcap(replace(v_kind, '_', ' ')) || ' ' || v_unit, 200)),
    case when v_code is null then null else encode(sha256(convert_to(v_code, 'utf8')), 'hex') end,
    case when v_code is null then null else right(v_code, 4) end,
    coalesce(item -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_wallet;
  null;
  return jsonb_build_object('walletId', v_wallet."id", 'code', case when v_code is null then null else substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4) end);
end;
$$;
revoke execute on function "better_supabase"."value_wallet_for"(uuid, jsonb, jsonb) from public, anon, authenticated;

-- Takes quantity out of one lot, as a consume, an expiry or a refund, and
-- returns the movement. The paid share of what leaves is the lot's paid
-- amount times the units removed so far over its quantity, rounded down and
-- differenced, so the shares add up to exactly what was paid. Internal.
create or replace function "better_supabase"."value_lot_remove"(lot_id uuid, take bigint, kind text, request_key text, slice integer, reference_type text, reference_id text, note text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_before bigint;
  v_portion bigint;
  v_left bigint;
  v_entry uuid;
begin
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = value_lot_remove.lot_id for update;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_lot."wallet_id";
  v_before := v_lot."quantity" - v_lot."remaining";
  v_portion := (floor(v_lot."paid"::numeric * (v_before + value_lot_remove.take) / v_lot."quantity")
    - floor(v_lot."paid"::numeric * v_before / v_lot."quantity"))::bigint;
  v_left := v_lot."remaining" - value_lot_remove.take;
  update "better_supabase"."value_lots" x set "remaining" = v_left,
      "released" = x."released" + case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
      "refunded" = x."refunded" + case when value_lot_remove.kind = 'refund' then v_portion else 0 end,
      "status" = case when v_left > 0 then x."status" when value_lot_remove.kind = 'expire' then 'expired' else 'exhausted' end
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("org_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "refund_amount", "currency", "balance_after",
    "reference_type", "reference_id", "request_key", "slice", "note", "actor_id")
  values (v_lot."org_id", v_lot."wallet_id", v_lot."id", value_lot_remove.kind, value_lot_remove.take,
    case when value_lot_remove.kind in ('consume', 'expire') then v_portion else 0 end,
    case when value_lot_remove.kind = 'refund' then v_portion else 0 end, v_lot."funding_currency", 0,
    value_lot_remove.reference_type, value_lot_remove.reference_id, value_lot_remove.request_key, value_lot_remove.slice, value_lot_remove.note, auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_move."wallet_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."org_id", 'stored_value.removed',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."org_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', -value_lot_remove.take),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."org_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(-value_lot_remove.take))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  
  if value_lot_remove.kind = 'consume' then
    null;
  elsif value_lot_remove.kind = 'expire' then
    null;
  else
    null;
  end if;
  return v_move."id";
end;
$$;
revoke execute on function "better_supabase"."value_lot_remove"(uuid, bigint, text, text, integer, text, text, text) from public, anon, authenticated;

-- Issues stored value into a wallet: a new lot, with an optional expiry and
-- the money paid for it. item: { walletId } or { partyType, partyId, kind,
-- unit }, or { kind: 'gift_card', unit } for a new card; quantity (minor
-- units for money, whole units for a pack), expiresAt, paid and fundingCurrency
-- (what the customer paid, in minor units, which books to deferred revenue),
-- source (purchase, grant, adjustment, migration), referenceType, referenceId,
-- requestKey (a repeat returns the first result), note, name, metadata. A new
-- gift card's code is in the result once and never again.
-- @bsb-human-only
create or replace function "better_supabase"."issue_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_found jsonb;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_qty bigint := (item ->> 'quantity')::bigint;
  v_paid bigint := coalesce((item ->> 'paid')::bigint, 0);
  v_currency text := upper(nullif(item ->> 'fundingCurrency', ''));
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_key text := nullif(item ->> 'requestKey', '');
  v_source text;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', issue_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_key is not null then
    select x.* into v_move from "better_supabase"."value_movements" x
      where x."org_id" = issue_stored_value.tenant and x."request_key" = v_key and x."kind" = 'issue';
    if found then
      select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_move."wallet_id";
      select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_move."lot_id";
      return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."org_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."org_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', null);
    end if;
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_paid < 0 then
    raise exception 'paid must be zero or more' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_issue"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using issue_stored_value.tenant, v_qty;
    end if;
  end;
  v_found := "better_supabase"."value_wallet_for"(issue_stored_value.tenant, item);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = (v_found ->> 'walletId')::uuid for update;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  if v_paid > 0 and v_currency is null then
    v_currency := case when v_wallet."unit" ~ '^[A-Z]{3}$' then v_wallet."unit" end;
  end if;
  if v_paid > 0 and v_currency is null then
    raise exception 'paid on a pack in units needs fundingCurrency' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_expires is null and v_wallet."kind" = 'gift_card' and 0 > 0 then
    v_expires := now() + make_interval(days => 0);
  end if;
  v_source := coalesce(nullif(item ->> 'source', ''), case when v_paid > 0 then 'purchase' else 'grant' end);
  insert into "better_supabase"."value_lots" ("org_id", "wallet_id", "quantity", "remaining", "paid", "funding_currency", "expires_at", "source",
    "reference_type", "reference_id", "note", "created_by")
  values (v_wallet."org_id", v_wallet."id", v_qty, v_qty, v_paid, case when v_paid > 0 then v_currency end, v_expires, v_source,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''), auth.uid())
  returning * into v_lot;
  insert into "better_supabase"."value_movements" ("org_id", "wallet_id", "lot_id", "kind", "quantity", "currency", "balance_after", "reference_type", "reference_id",
    "request_key", "slice", "note", "actor_id")
  values (v_wallet."org_id", v_wallet."id", v_lot."id", 'issue', v_qty, v_lot."funding_currency", 0, v_lot."reference_type", v_lot."reference_id",
    v_key, 0, v_lot."note", auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."org_id", 'stored_value.issued',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."org_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_qty),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."org_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_qty))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_issue"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_move."id";
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'lot', jsonb_build_object('id', v_lot."id", 'organizationId', v_lot."org_id", 'walletId', v_lot."wallet_id", 'quantity', v_lot."quantity"::text,
      'remaining', v_lot."remaining"::text, 'paid', v_lot."paid"::text, 'fundingCurrency', v_lot."funding_currency", 'released', v_lot."released"::text,
      'refunded', v_lot."refunded"::text, 'expiresAt', v_lot."expires_at", 'status', v_lot."status", 'source', v_lot."source",
      'referenceType', v_lot."reference_type", 'referenceId', v_lot."reference_id", 'note', v_lot."note", 'createdAt', v_lot."created_at"), 'movement', jsonb_build_object('id', v_move."id", 'organizationId', v_move."org_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at"), 'code', v_found ->> 'code');
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format or check_violation or not_null_violation then
    raise exception 'stored value needs a quantity above zero, a paid amount of zero or more, valid dates and a valid wallet' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."issue_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Spends quantity from a wallet, earliest expiry first. item: { walletId } or
-- { code } (a gift card) or { partyType, partyId, kind, unit }; quantity;
-- referenceType and referenceId (the booking or invoice it pays for);
-- requestKey (a repeat returns the first result); note. Fails with
-- STORED_VALUE_INSUFFICIENT when the usable balance is short, and uses
-- nothing then. A lot that is past its expiry is not spent.
-- @bsb-human-only
create or replace function "better_supabase"."consume_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', consume_stored_value.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if nullif(item ->> 'code', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."org_id" = consume_stored_value.tenant
        and x."code_hash" = encode(sha256(convert_to(upper(replace(item ->> 'code', '-', '')), 'utf8')), 'hex') for update;
  elsif nullif(item ->> 'walletId', '') is not null then
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."org_id" = consume_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  else
    select * into v_wallet from "better_supabase"."value_wallets" x
      where x."org_id" = consume_stored_value.tenant and x."kind" = v_kind and x."unit" = v_unit
        and x."party_type" = item ->> 'partyType' and x."party_id" = item ->> 'partyId' for update;
  end if;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."org_id" = v_wallet."org_id" and x."request_key" = v_key and x."kind" = 'consume') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."org_id" = v_wallet."org_id" and y."request_key" = v_key and y."kind" = 'consume'), '[]'::jsonb));
  end if;
  if v_qty is null or v_qty <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_wallet."status" <> 'active' then
    raise exception 'the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_WALLET_CLOSED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_stored_value_consume"(uuid, bigint)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::bigint)', v_hook::oid::regproc)
        using v_wallet."id", v_qty;
    end if;
  end;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) < v_qty then
    raise exception 'the wallet holds less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_INSUFFICIENT';
  end if;
  v_left := v_qty;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", v_left);
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'consume', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'stored value needs a quantity above zero and valid ids' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."consume_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Takes unused paid value back. item: { walletId } with lotId (one lot) or
-- without (every lot that was paid for), quantity (default all that remains),
-- requestKey, note. Free value is not refundable. The paid share of what is
-- refunded is returned in refundAmount and books as deferred revenue against
-- bank.
-- @bsb-human-only
create or replace function "better_supabase"."refund_stored_value"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_want bigint := (item ->> 'quantity')::bigint;
  v_key text := nullif(item ->> 'requestKey', '');
  v_take bigint;
  v_slice integer := 0;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', refund_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."org_id" = refund_stored_value.tenant and x."id" = (item ->> 'walletId')::uuid for update;
  if not found then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_key is not null and exists (select 1 from "better_supabase"."value_movements" x where x."org_id" = v_wallet."org_id" and x."request_key" = v_key and x."kind" = 'refund') then
    return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', coalesce((
      select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice") from "better_supabase"."value_movements" y
      where y."org_id" = v_wallet."org_id" and y."request_key" = v_key and y."kind" = 'refund'), '[]'::jsonb));
  end if;
  if v_want is not null and v_want <= 0 then
    raise exception 'quantity must be a whole number above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."value_lots" x where x."wallet_id" = v_wallet."id" and x."paid" = 0
      and x."id" = nullif(item ->> 'lotId', '')::uuid) then
    raise exception 'value that was granted free cannot be refunded' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."wallet_id" = v_wallet."id" and x."status" = 'active' and x."remaining" > 0 and x."paid" > 0
      and (nullif(item ->> 'lotId', '') is null or x."id" = (item ->> 'lotId')::uuid)
    order by x."expires_at" nulls last, x."created_at", x."id"
    for update
  loop
    v_take := least(v_lot."remaining", coalesce(v_want, v_lot."remaining"));
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_take, 'refund', v_key, v_slice, nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), nullif(item ->> 'note', ''));
    v_ids := v_ids || v_id;
    v_slice := v_slice + 1;
    v_want := case when v_want is null then null else v_want - v_take end;
    exit when v_want = 0;
  end loop;
  if v_want is not null and v_want > 0 or cardinality(v_ids) = 0 then
    raise exception 'the wallet holds no paid value to refund, or less than the quantity asked for' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_REFUNDABLE';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") order by y."slice"), '[]'::jsonb) into v_out from "better_supabase"."value_movements" y where y."id" = any(v_ids);
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_wallet."id";
  return jsonb_build_object('wallet', jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at"), 'movements', v_out);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a refund needs a wallet and a quantity above zero' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."refund_stored_value"(uuid, jsonb) to authenticated, service_role;

-- Gives back what a consume movement took, to the lot it came from. The lot
-- must not have expired or been refunded. Books the release back.
-- @bsb-human-only
create or replace function "better_supabase"."restore_stored_value"(movement_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old "better_supabase"."value_movements"%rowtype;
  v_move "better_supabase"."value_movements"%rowtype;
  v_wallet "better_supabase"."value_wallets"%rowtype;
  v_lot "better_supabase"."value_lots"%rowtype;
  v_entry uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."value_movements" x where x."id" = restore_stored_value.movement_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."org_id", 'stored_value.redeem'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = v_old."wallet_id" for update;
  select * into v_lot from "better_supabase"."value_lots" x where x."id" = v_old."lot_id" for update;
  if v_old."kind" <> 'consume' then
    raise exception 'only a consume movement can be restored' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if exists (select 1 from "better_supabase"."value_movements" x where x."restores_id" = v_old."id") then
    raise exception 'the movement was restored already' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  if v_lot."status" = 'expired' or v_lot."refunded" > 0 or v_wallet."status" <> 'active' then
    raise exception 'the lot expired or was refunded, or the wallet is closed' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_RESTORABLE';
  end if;
  update "better_supabase"."value_lots" x set "remaining" = x."remaining" + v_old."quantity", "released" = x."released" - v_old."revenue_amount",
      "status" = 'active'
    where x."id" = v_lot."id";
  insert into "better_supabase"."value_movements" ("org_id", "wallet_id", "lot_id", "kind", "quantity", "revenue_amount", "currency", "balance_after", "reference_type", "reference_id",
    "restores_id", "request_key", "slice", "note", "actor_id")
  values (v_old."org_id", v_old."wallet_id", v_old."lot_id", 'restore', v_old."quantity", -v_old."revenue_amount", v_old."currency", 0, v_old."reference_type", v_old."reference_id",
    v_old."id", null, 0, nullif(restore_stored_value.note, ''), auth.uid())
  returning * into v_move;
  update "better_supabase"."value_movements" x set "balance_after" = (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) where x."id" = v_move."id" returning * into v_move;
  v_entry := "better_supabase"."ledger_post"(v_wallet."org_id", 'stored_value.restored',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."org_id", 'stored_value', 'stored-value:' || v_wallet."id"::text, 'Stored value', v_wallet."unit", 0::smallint,
          'value_wallets', v_wallet."id"::text, null, false, 'stored_value.read', 'stored-value', jsonb_build_object('walletId', v_wallet."id")), 'amount', v_old."quantity"),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_wallet."org_id", 'stored_value_pool', 'stored-value:pool:' || v_wallet."unit", 'Stored value pool', v_wallet."unit", 0::smallint,
          null, null, null, true, 'stored_value.read', 'stored-value', null), 'amount', -(v_old."quantity"))),
      'value_movements', v_move."id"::text, null, 'stored-value:' || v_move."id"::text, clock_timestamp(), jsonb_build_object('walletId', v_wallet."id"));
  update "better_supabase"."value_movements" x set "ledger_transaction_id" = v_entry where x."id" = v_move."id";
  
  null;
  return jsonb_build_object('id', v_move."id", 'organizationId', v_move."org_id", 'walletId', v_move."wallet_id", 'lotId', v_move."lot_id", 'kind', v_move."kind",
      'quantity', v_move."quantity"::text, 'revenueAmount', v_move."revenue_amount"::text, 'refundAmount', v_move."refund_amount"::text, 'currency', v_move."currency",
      'balanceAfter', v_move."balance_after"::text, 'referenceType', v_move."reference_type", 'referenceId', v_move."reference_id", 'restores', v_move."restores_id",
      'note', v_move."note", 'actorId', v_move."actor_id", 'createdAt', v_move."created_at");
end;
$$;
revoke execute on function "better_supabase"."restore_stored_value"(uuid, text) from public, anon;
grant execute on function "better_supabase"."restore_stored_value"(uuid, text) to authenticated, service_role;

-- Expires every lot whose expiry has passed (as_of, now by default): what is
-- left of it leaves the wallet, and the paid share of it goes to revenue.
-- Returns the lots it expired. A cron job holds manage.
create or replace function "better_supabase"."expire_stored_value"(tenant uuid, as_of timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lot "better_supabase"."value_lots"%rowtype;
  v_id uuid;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', expire_stored_value.tenant, 'stored_value.manage'), false)) then
    raise exception 'not allowed to manage stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  for v_lot in
    select * from "better_supabase"."value_lots" x
    where x."org_id" = expire_stored_value.tenant and x."status" = 'active' and x."remaining" > 0
      and x."expires_at" <= coalesce(expire_stored_value.as_of, now())
    order by x."expires_at", x."id"
    for update skip locked
  loop
    v_id := "better_supabase"."value_lot_remove"(v_lot."id", v_lot."remaining", 'expire', null, 0, null, null, null);
    v_out := v_out || jsonb_build_array(jsonb_build_object('lotId', v_lot."id", 'walletId', v_lot."wallet_id", 'movementId', v_id, 'quantity', v_lot."remaining"::text));
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_stored_value_expire"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using expire_stored_value.tenant;
    end if;
  end;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."expire_stored_value"(uuid, timestamptz) to authenticated, service_role;

-- Closes a wallet: it takes no more value and gives none. Nothing may be left
-- in it, so refund or spend the balance first.
create or replace function "better_supabase"."close_value_wallet"(wallet_id uuid, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = close_value_wallet.wallet_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."org_id", 'stored_value.manage'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  if v_wallet."status" = 'closed' then
    return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
  end if;
  if (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) > 0 then
    raise exception 'the wallet still holds value' using errcode = 'PT409', hint = 'STORED_VALUE_NOT_EMPTY';
  end if;
  update "better_supabase"."value_wallets" x set "status" = 'closed', "updated_at" = now() where x."id" = v_wallet."id" returning * into v_wallet;
  null;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_value_wallet"(uuid, text) from public, anon;
grant execute on function "better_supabase"."close_value_wallet"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."get_value_wallet"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = get_value_wallet.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."org_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_value_wallet"(uuid) from public, anon;
grant execute on function "better_supabase"."get_value_wallet"(uuid) to authenticated, service_role;

-- A gift card by its code, with its balance, for the till or the portal.
-- Spending it needs redeem. An unknown code returns null, whatever the case
-- or the dashes.
create or replace function "better_supabase"."find_gift_card"(tenant uuid, code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', find_gift_card.tenant, 'stored_value.redeem'), false)) then
    raise exception 'not allowed to spend stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  select * into v_wallet from "better_supabase"."value_wallets" x
    where x."org_id" = find_gift_card.tenant
      and x."code_hash" = encode(sha256(convert_to(upper(replace(coalesce(find_gift_card.code, ''), '-', '')), 'utf8')), 'hex');
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_wallet."id", 'organizationId', v_wallet."org_id", 'partyType', v_wallet."party_type", 'partyId', v_wallet."party_id",
      'kind', v_wallet."kind", 'unit', v_wallet."unit", 'name', v_wallet."name", 'status', v_wallet."status", 'codeHint', v_wallet."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = v_wallet."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', v_wallet."metadata", 'createdBy', v_wallet."created_by",
      'createdAt', v_wallet."created_at", 'updatedAt', v_wallet."updated_at");
end;
$$;
revoke execute on function "better_supabase"."find_gift_card"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_gift_card"(uuid, text) to authenticated, service_role;

-- Wallets, newest first. filters is { kind, unit, status, partyType, partyId
-- (each a value or a list), search, sort, direction, facet, count, limit,
-- after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_value_wallets"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_value_wallets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_value_wallets.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind', 'unit', 'status') then
      raise exception 'facet is one of kind, unit, status' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text when 'unit' then (x."unit")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."value_wallets" x
      where x."org_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."org_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."org_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."org_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."org_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'STORED_VALUE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'partyType', x."party_type", 'partyId', x."party_id",
      'kind', x."kind", 'unit', x."unit", 'name', x."name", 'status', x."status", 'codeHint', x."code_hint",
      'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'metadata', x."metadata", 'createdBy', x."created_by",
      'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."value_wallets" x
      where x."org_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."value_wallets" x
      where x."org_id" = list_value_wallets.tenant
        and (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'unit' is not null
        and jsonb_typeof(v_filters -> 'unit') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'unit') = 'array'
          and jsonb_array_length(v_filters -> 'unit') = 0
        )
      )
      or (x."unit")::text = any((case
        when jsonb_typeof(v_filters -> 'unit') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'unit'))
        else array[v_filters ->> 'unit']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyType' is not null
        and jsonb_typeof(v_filters -> 'partyType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyType') = 'array'
          and jsonb_array_length(v_filters -> 'partyType') = 0
        )
      )
      or (x."party_type")::text = any((case
        when jsonb_typeof(v_filters -> 'partyType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyType'))
        else array[v_filters ->> 'partyType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'partyId' is not null
        and jsonb_typeof(v_filters -> 'partyId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'partyId') = 'array'
          and jsonb_array_length(v_filters -> 'partyId') = 0
        )
      )
      or (x."party_id")::text = any((case
        when jsonb_typeof(v_filters -> 'partyId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'partyId'))
        else array[v_filters ->> 'partyId']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_value_wallets"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_value_lots"(wallet_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_lots.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."org_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'walletId', y."wallet_id", 'quantity', y."quantity"::text,
      'remaining', y."remaining"::text, 'paid', y."paid"::text, 'fundingCurrency', y."funding_currency", 'released', y."released"::text,
      'refunded', y."refunded"::text, 'expiresAt', y."expires_at", 'status', y."status", 'source', y."source",
      'referenceType', y."reference_type", 'referenceId', y."reference_id", 'note', y."note", 'createdAt', y."created_at") order by y."expires_at" nulls last, y."created_at", y."id") from "better_supabase"."value_lots" y where y."wallet_id" = v_wallet."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_lots"(uuid) from public, anon;
grant execute on function "better_supabase"."list_value_lots"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_value_movements"(wallet_id uuid, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_wallet "better_supabase"."value_wallets"%rowtype;
begin
  select * into v_wallet from "better_supabase"."value_wallets" x where x."id" = list_value_movements.wallet_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_wallet."org_id", 'stored_value.read'), false)) then
    raise exception 'no such wallet you can use' using errcode = 'P0002', hint = 'STORED_VALUE_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(z.item order by z.created_at desc, z.id) from (
      select y."id" as id, y."created_at" as created_at, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'walletId', y."wallet_id", 'lotId', y."lot_id", 'kind', y."kind",
      'quantity', y."quantity"::text, 'revenueAmount', y."revenue_amount"::text, 'refundAmount', y."refund_amount"::text, 'currency', y."currency",
      'balanceAfter', y."balance_after"::text, 'referenceType', y."reference_type", 'referenceId', y."reference_id", 'restores', y."restores_id",
      'note', y."note", 'actorId', y."actor_id", 'createdAt', y."created_at") as item from "better_supabase"."value_movements" y
      where y."wallet_id" = v_wallet."id"
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_value_movements.max_rows, 100), 1), 1000)
    ) z), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_value_movements"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_value_movements"(uuid, integer) to authenticated, service_role;

-- What a customer holds: one row per wallet that is not closed, with its
-- balance and the next expiry.
create or replace function "better_supabase"."value_balances"(tenant uuid, party_type text, party_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', value_balances.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('walletId', x."id", 'kind', x."kind", 'unit', x."unit", 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text,
      'nextExpiry', (select min(b."expires_at") from "better_supabase"."value_lots" b where b."wallet_id" = x."id" and b."status" = 'active' and b."remaining" > 0 and b."expires_at" > now()))
      order by x."kind", x."unit")
    from "better_supabase"."value_wallets" x
    where x."org_id" = value_balances.tenant and x."party_type" = value_balances.party_type and x."party_id" = value_balances.party_id and x."status" <> 'closed'
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."value_balances"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."value_balances"(uuid, text, text) to authenticated, service_role;

-- The liability for stored value that was paid for: per currency, what was
-- paid in, what already went to revenue or back to customers, and what is
-- outstanding. Plus the units outstanding per unit, which an expiry will
-- release. It is the balance of deferred revenue that stored value accounts
-- for.
create or replace function "better_supabase"."stored_value_liability"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', stored_value_liability.tenant, 'stored_value.read'), false)) then
    raise exception 'not allowed to read stored value' using errcode = '42501', hint = 'STORED_VALUE_FORBIDDEN';
  end if;
  return jsonb_build_object(
    'currencies', coalesce((
      select jsonb_agg(jsonb_build_object('currency', z.currency, 'paid', z.paid::text, 'released', z.released::text, 'refunded', z.refunded::text,
        'outstanding', (z.paid - z.released - z.refunded)::text) order by z.currency)
      from (
        select x."funding_currency" as currency, sum(x."paid") as paid, sum(x."released") as released, sum(x."refunded") as refunded
        from "better_supabase"."value_lots" x where x."org_id" = stored_value_liability.tenant and x."paid" > 0 group by x."funding_currency"
      ) z), '[]'::jsonb),
    'units', coalesce((
      select jsonb_agg(jsonb_build_object('unit', z.unit, 'outstanding', z.remaining::text) order by z.unit)
      from (
        select y."unit" as unit, sum(x."remaining") as remaining
        from "better_supabase"."value_lots" x join "better_supabase"."value_wallets" y on y."id" = x."wallet_id"
        where x."org_id" = stored_value_liability.tenant and x."status" = 'active' and x."remaining" > 0
        group by y."unit"
      ) z), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."stored_value_liability"(uuid) from public, anon;
grant execute on function "better_supabase"."stored_value_liability"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."value_wallets" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_wallets" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_wallets" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_wallets" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_lots" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_lots" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_lots" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_lots" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."value_movements" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('stored_value.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."value_movements" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."value_movements" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."value_movements" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."value_wallets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_192_stored_value.sql
-- better-supabase module: stored-value
-- @bsb-block-data stored-value
-- @bsb-hash sha256:23400a55930bbff0caf06b7caf294847a2b71d7db60aa63b4fb7e55ba32471aa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('stored-value', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
