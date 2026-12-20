-- ==== alone: schema supabase/schemas/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block warranty@2 managed
-- @bsb-hash sha256:98e000cf291dacc6d128a319efa09a135f3b780a612048014dd0487ce0a21955
-- Warranty claims, for an asset or for a part or purchase without one: the supplier or manufacturer, part and labour lines with serials, the covered and approved amounts, receipts, a status, a decision and attachments on the claim.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Warranty claims: a supplier or manufacturer, an optional asset, a covered amount and
-- a decision. Status moves draft, submitted, approved or denied, then closed.

create table "better_supabase"."warranty_claims" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_warranty_claims_title_check check (char_length("title") >= 1 and char_length("title") <= 200),
  "supplier_id" uuid,
  "manufacturer" text,
  "asset_id" uuid,
  "amount" bigint not null constraint bsb_warranty_claims_amount_check check ("amount" >= 0),
  "currency" text not null constraint bsb_warranty_claims_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'draft' constraint bsb_warranty_claims_status_check check ("status" in ('draft', 'submitted', 'approved', 'denied', 'closed')),
  "decision" text,
  "decided_at" timestamptz,
  "decided_by" uuid,
  -- The supplier's return or RMA number.
  "reference" text constraint bsb_warranty_claims_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  -- The record the claim came from, such as the work order that replaced the part.
  "source_type" text constraint bsb_warranty_claims_source_type_check check ("source_type" is null or "source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text,
  -- What the supplier agreed to pay, at most amount, and what it paid so far.
  "approved_amount" bigint constraint bsb_warranty_claims_check check ("approved_amount" is null or "approved_amount" >= 0 and "approved_amount" <= "amount"),
  "received_amount" bigint not null default 0 constraint bsb_warranty_claims_received_amount_check check ("received_amount" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  -- A claim names the supplier, the manufacturer, or both.
  constraint bsb_warranty_claims_check1 check ("supplier_id" is not null or nullif(btrim("manufacturer"), '') is not null),
  constraint bsb_warranty_claims_check2 check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_warranty_claims_check3 check ("received_amount" <= coalesce("approved_amount", 0)),
  unique ("tenant_id", "id")
);
create index "bsb_warranty_claims_asset_idx" on "better_supabase"."warranty_claims" ("tenant_id", "asset_id") where "asset_id" is not null;
create index "bsb_warranty_claims_status_idx" on "better_supabase"."warranty_claims" ("tenant_id", "status");
create index "bsb_warranty_claims_source_idx" on "better_supabase"."warranty_claims" ("tenant_id", "source_type", "source_id") where "source_id" is not null;
alter table "better_supabase"."warranty_claims" enable row level security;
revoke all on "better_supabase"."warranty_claims" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claims" to authenticated;
grant all on "better_supabase"."warranty_claims" to service_role;
create policy bsb_warranty_claims_read on "better_supabase"."warranty_claims"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- One item a claim asks for: a part (with the serial of the part replaced),
-- labour or another cost, in the claim's currency.
create table "better_supabase"."warranty_claim_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "position" integer not null default 0,
  "kind" text not null constraint bsb_warranty_claim_lines_kind_check check ("kind" in ('part', 'labour', 'other')),
  "description" text not null constraint bsb_warranty_claim_lines_description_check check (char_length("description") >= 1 and char_length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_warranty_claim_lines_quantity_check check ("quantity" > 0),
  "amount" bigint not null constraint bsb_warranty_claim_lines_amount_check check ("amount" >= 0),
  "serial" text constraint bsb_warranty_claim_lines_serial_check check ("serial" is null or char_length("serial") >= 1 and char_length("serial") <= 120),
  -- A labour line names the manufacturer's labour-time code and the minutes it allows.
  "labour_code" text constraint bsb_warranty_claim_lines_labour_code_check check ("labour_code" is null or char_length("labour_code") >= 1 and char_length("labour_code") <= 40),
  "labour_minutes" integer constraint bsb_warranty_claim_lines_labour_minutes_check check ("labour_minutes" is null or "labour_minutes" >= 0),
  constraint bsb_warranty_claim_lines_check check ("kind" = 'labour' or ("labour_code" is null and "labour_minutes" is null)),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_lines_claim_idx" on "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position");
create index "bsb_warranty_claims_lines_serial_idx" on "better_supabase"."warranty_claim_lines" ("tenant_id", "serial") where "serial" is not null;
alter table "better_supabase"."warranty_claim_lines" enable row level security;
revoke all on "better_supabase"."warranty_claim_lines" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_lines" to authenticated;
grant all on "better_supabase"."warranty_claim_lines" to service_role;
create policy bsb_warranty_claims_lines_read on "better_supabase"."warranty_claim_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- What the manufacturer reported back on a submitted claim.
create table "better_supabase"."warranty_claim_feedback" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "status" text not null constraint bsb_warranty_claim_feedback_status_check check ("status" in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid')),
  "message" text constraint bsb_warranty_claim_feedback_message_check check ("message" is null or char_length("message") >= 1 and char_length("message") <= 2000),
  "reference" text constraint bsb_warranty_claim_feedback_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  "recorded_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_feedback_claim_idx" on "better_supabase"."warranty_claim_feedback" ("tenant_id", "claim_id", "created_at");
alter table "better_supabase"."warranty_claim_feedback" enable row level security;
revoke all on "better_supabase"."warranty_claim_feedback" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_feedback" to authenticated;
grant all on "better_supabase"."warranty_claim_feedback" to service_role;
create policy bsb_warranty_claims_feedback_read on "better_supabase"."warranty_claim_feedback"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- An amount the manufacturer paid, credited back onto the record the claim
-- came from, such as the work order that carried the repair.
create table "better_supabase"."warranty_claim_credits" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "source_type" text not null constraint bsb_warranty_claim_credits_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text not null,
  "amount" bigint not null constraint bsb_warranty_claim_credits_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_warranty_claim_credits_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "note" text constraint bsb_warranty_claim_credits_note_check check ("note" is null or char_length("note") >= 1 and char_length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_credits_claim_idx" on "better_supabase"."warranty_claim_credits" ("tenant_id", "claim_id");
create index "bsb_warranty_claims_credits_source_idx" on "better_supabase"."warranty_claim_credits" ("tenant_id", "source_type", "source_id");
alter table "better_supabase"."warranty_claim_credits" enable row level security;
revoke all on "better_supabase"."warranty_claim_credits" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_credits" to authenticated;
grant all on "better_supabase"."warranty_claim_credits" to service_role;
create policy bsb_warranty_claims_credits_read on "better_supabase"."warranty_claim_credits"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- A draft claim for an asset, covered for amount in currency's minor units.
-- supplierId or manufacturer is required. Needs warranty.write.
create or replace function "better_supabase"."create_warranty_claim"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_title text;
  v_asset text;
  v_supplier text;
  v_manufacturer text;
  v_amount text;
  v_currency text;
  v_reference text;
  v_source_type text;
  v_source_id text;
  v_lines jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_warranty_claim.tenant is not null and coalesce(better_supabase.can('tenant', create_warranty_claim.tenant, 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if jsonb_typeof(create_warranty_claim.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  v_title := btrim(create_warranty_claim.input ->> 'title');
  v_asset := nullif(create_warranty_claim.input ->> 'assetId', '');
  v_supplier := nullif(create_warranty_claim.input ->> 'supplierId', '');
  v_manufacturer := nullif(btrim(create_warranty_claim.input ->> 'manufacturer'), '');
  v_amount := create_warranty_claim.input ->> 'amount';
  v_currency := upper(btrim(create_warranty_claim.input ->> 'currency'));
  v_reference := nullif(btrim(create_warranty_claim.input ->> 'reference'), '');
  v_source_type := nullif(create_warranty_claim.input #>> '{source,type}', '');
  v_source_id := nullif(create_warranty_claim.input #>> '{source,id}', '');
  v_lines := create_warranty_claim.input -> 'lines';
  if v_amount is null and v_lines is not null then
    v_amount := '0';
  end if;
  if v_title is null or char_length(v_title) not between 1 and 200 then
    raise exception 'title must be 1 to 200 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_asset is not null and v_asset !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is not null and v_supplier !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'supplierId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is null and v_manufacturer is null then
    raise exception 'a claim names a supplier or a manufacturer' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_amount is null or v_amount !~ '^[0-9]+$' then
    raise exception 'amount is minor units, as digits' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is an ISO 4217 code' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if (v_source_type is null) <> (v_source_id is null) or v_source_type !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'source is { type, id } with a lowercase type' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if char_length(v_reference) > 120 then
    raise exception 'reference is at most 120 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  insert into "better_supabase"."warranty_claims" (
    "tenant_id", "title", "supplier_id", "manufacturer", "asset_id",
    "amount", "currency", "reference", "source_type", "source_id", "created_by"
  ) values (
    create_warranty_claim.tenant, v_title, v_supplier::uuid, v_manufacturer, v_asset::uuid,
    v_amount::bigint, v_currency, v_reference, v_source_type, v_source_id, auth.uid()
  ) returning * into v_row;
  if v_lines is not null then
    if jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(v_lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
    update "better_supabase"."warranty_claims" x set "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0)
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) to authenticated, service_role;

-- draft -> submitted. Needs warranty.write.
create or replace function "better_supabase"."submit_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = submit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  update "better_supabase"."warranty_claims" x set "status" = 'submitted', "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."submit_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."submit_warranty_claim"(uuid) to authenticated, service_role;

-- submitted -> approved or denied, then either -> closed.
-- Approving or denying stores the decision. Needs warranty.decide.
-- The state machine allows the same edges when it is installed.
create or replace function "better_supabase"."decide_warranty_claim"(claim_id uuid, next_status text, decision text, approved_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_decision text := nullif(btrim(decide_warranty_claim.decision), '');
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = decide_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if not (
    (v_row."status" = 'submitted' and decide_warranty_claim.next_status in ('approved', 'denied'))
    or (v_row."status" in ('approved', 'denied') and decide_warranty_claim.next_status = 'closed')
  ) then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if decide_warranty_claim.next_status in ('approved', 'denied') and v_decision is null then
    raise exception 'a decision says why the claim was approved or denied' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if decide_warranty_claim.approved_amount is not null and (
    decide_warranty_claim.next_status <> 'approved'
    or decide_warranty_claim.approved_amount not between 0 and v_row."amount"
  ) then
    raise exception 'an approved amount comes with approved and is at most the claimed amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "status" = decide_warranty_claim.next_status,
    "decision" = case when decide_warranty_claim.next_status in ('approved', 'denied') then v_decision else x."decision" end,
    "decided_at" = case when decide_warranty_claim.next_status in ('approved', 'denied') then now() else x."decided_at" end,
    "decided_by" = case when decide_warranty_claim.next_status in ('approved', 'denied') then auth.uid() else x."decided_by" end,
    "approved_amount" = case decide_warranty_claim.next_status
      when 'approved' then coalesce(decide_warranty_claim.approved_amount, x."amount")
      when 'denied' then 0
      else x."approved_amount"
    end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'closed' then
    null;
  else
    null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) from public, anon;
grant execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) to authenticated, service_role;

-- Replaces a draft claim's lines; amount becomes their total. Needs
-- warranty.write.
create or replace function "better_supabase"."set_warranty_claim_lines"(claim_id uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = set_warranty_claim_lines.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if jsonb_typeof(set_warranty_claim_lines.lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(set_warranty_claim_lines.lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  update "better_supabase"."warranty_claims" x set
    "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) to authenticated, service_role;

-- Books an amount the supplier paid or credited on an approved claim. The
-- total received can't pass the approved amount. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_claim_receipt"(claim_id uuid, amount bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_claim_receipt.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" not in ('approved', 'closed') or v_row."approved_amount" is null then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_claim_receipt.amount is null or record_warranty_claim_receipt.amount <= 0
      or v_row."received_amount" + record_warranty_claim_receipt.amount > v_row."approved_amount" then
    raise exception 'a receipt is above 0 and the total stays within the approved amount' using errcode = '22023', hint = 'WARRANTY_RECEIPT_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "received_amount" = x."received_amount" + record_warranty_claim_receipt.amount,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) from public, anon;
grant execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) to authenticated, service_role;


-- Files what the manufacturer reported back on a submitted claim: status is
-- one of received, in_review, more_information, accepted, rejected, paid. A reference, such as
-- the manufacturer's claim number, replaces the claim's. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_feedback"(claim_id uuid, status text, message text default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_message text := nullif(btrim(record_warranty_feedback.message), '');
  v_reference text := nullif(btrim(record_warranty_feedback.reference), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_feedback.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_feedback.status is null or record_warranty_feedback.status not in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid') then
    raise exception 'feedback status is one of received, in_review, more_information, accepted, rejected, paid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_feedback" ("tenant_id", "claim_id", "status", "message", "reference", "recorded_by", "created_at")
    values (v_row."tenant_id", v_row."id", record_warranty_feedback.status, v_message, v_reference, auth.uid(), clock_timestamp());
    update "better_supabase"."warranty_claims" x set "reference" = coalesce(v_reference, x."reference"), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  exception when check_violation then
    raise exception 'a message is 1 to 2000 characters and a reference 1 to 120' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) to authenticated, service_role;

-- Books an amount back onto the record the claim came from, such as its work
-- order. The claim needs a source, and the credits can't pass what the
-- manufacturer paid. Needs warranty.decide.
create or replace function "better_supabase"."credit_warranty_claim"(claim_id uuid, amount bigint, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_note text := nullif(btrim(credit_warranty_claim.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = credit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."source_id" is null then
    raise exception 'a credit goes back onto the record the claim came from; the claim has no source' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if credit_warranty_claim.amount is null or credit_warranty_claim.amount <= 0
      or coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0) + credit_warranty_claim.amount > v_row."received_amount" then
    raise exception 'a credit is above 0 and the credits stay within what the manufacturer paid' using errcode = '22023', hint = 'WARRANTY_CREDIT_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_credits" ("tenant_id", "claim_id", "source_type", "source_id", "amount", "currency", "note", "created_by")
    values (v_row."tenant_id", v_row."id", v_row."source_type", v_row."source_id", credit_warranty_claim.amount, v_row."currency", v_note, auth.uid());
  exception when check_violation then
    raise exception 'a note is 1 to 500 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) from public, anon;
grant execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) to authenticated, service_role;

-- The credits booked back onto one record, such as a work order, oldest
-- first. Needs warranty.read.
create or replace function "better_supabase"."list_warranty_credits"(tenant uuid, source_type text, source_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_credits.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_credits.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', k."id", 'claimId', k."claim_id", 'sourceType', k."source_type", 'sourceId', k."source_id", 'amount', k."amount"::text, 'currency', k."currency", 'note', k."note", 'createdAt', k."created_at") order by k."created_at", k."id")
    from "better_supabase"."warranty_claim_credits" k
    where k."tenant_id" = list_warranty_credits.tenant and k."source_type" = list_warranty_credits.source_type and k."source_id" = list_warranty_credits.source_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) to authenticated, service_role;


-- A claim by id. Needs warranty.read.
create or replace function "better_supabase"."get_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = get_warranty_claim.claim_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."get_warranty_claim"(uuid) to authenticated, service_role;

-- Claims of an organization, newest first. filters is { status, assetId (each a
-- value or a list of them), sort, direction, facet, count, limit, after,
-- paged, total, totalCap } (ADR 0749).
-- Needs warranty.read.
create or replace function "better_supabase"."list_warranty_claims"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_warranty_claims.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_claims.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_claims.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'status') = 'array' then v_filters -> 'status' else jsonb_build_array(v_filters -> 'status') end) s
    where s not in ('draft', 'submitted', 'approved', 'denied', 'closed')
  ) then
    raise exception 'status is not a warranty status' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'assetId') = 'array' then v_filters -> 'assetId' else jsonb_build_array(v_filters -> 'assetId') end) s
    where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  ) then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'WARRANTY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
      select 1 from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'amount') then
    raise exception 'sort is one of createdAt, amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."amount", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."amount" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (
          x."amount" <= (v_after ->> 0)::bigint
          and (
            (x."amount" < (v_after ->> 0)::bigint)
            or (x."amount" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."amount" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) to authenticated, service_role;


-- B12: warranty claim lines approved amount, coverage decision link, invoice_warranty_claim
alter table "better_supabase"."warranty_claim_lines"
  add column approved_amount numeric,
  add column coverage_decision_id uuid,
  add column source_type text,
  add column source_id uuid;

alter table "better_supabase"."warranty_claims"
  add column supplier_invoice_id uuid;

create or replace function "better_supabase"."invoice_warranty_claim"(
  claim uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row "better_supabase"."warranty_claims"%rowtype;
  _approved numeric;
begin
  select * into _row from "better_supabase"."warranty_claims" where id = claim;
  if not found then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.read'), false)) then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.write'), false)) then
    raise exception 'not allowed to invoice warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  select coalesce(sum(coalesce(approved_amount, amount, 0)), 0) into _approved
  from "better_supabase"."warranty_claim_lines"
  where claim_id = claim;
  return jsonb_build_object(
    'claimId', claim,
    'approvedAmount', _approved,
    'supplierInvoiceId', _row.supplier_invoice_id
  );
end;
$$;
create trigger bsb_transition_warranty_claim before insert or update of "status" on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_transition_warranty_claim();
create trigger bsb_insert_status_warranty_claim before insert on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_insert_status_warranty_claim();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claims" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claims" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claims" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claims" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_feedback" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_feedback" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_credits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_credits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_credits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_credits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."warranty_claims"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block-data warranty
-- @bsb-hash sha256:f11159a06fcec26c962185d484ef4eeef74da44d79c26701a0fff694ecbc7990
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('warranty', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block warranty@2 managed
-- @bsb-hash sha256:c516b3132b6b91cd5a609cc89b457c5a5d2573baee58997a42fb1b8380deabe4
-- Warranty claims, for an asset or for a part or purchase without one: the supplier or manufacturer, part and labour lines with serials, the covered and approved amounts, receipts, a status, a decision and attachments on the claim.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Warranty claims: a supplier or manufacturer, an optional asset, a covered amount and
-- a decision. Status moves draft, submitted, approved or denied, then closed.

create table "better_supabase"."warranty_claims" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_warranty_claims_title_check check (char_length("title") >= 1 and char_length("title") <= 200),
  "supplier_id" uuid,
  "manufacturer" text,
  "asset_id" uuid,
  "amount" bigint not null constraint bsb_warranty_claims_amount_check check ("amount" >= 0),
  "currency" text not null constraint bsb_warranty_claims_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'draft' constraint bsb_warranty_claims_status_check check ("status" in ('draft', 'submitted', 'approved', 'denied', 'closed')),
  "decision" text,
  "decided_at" timestamptz,
  "decided_by" uuid,
  -- The supplier's return or RMA number.
  "reference" text constraint bsb_warranty_claims_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  -- The record the claim came from, such as the work order that replaced the part.
  "source_type" text constraint bsb_warranty_claims_source_type_check check ("source_type" is null or "source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text,
  -- What the supplier agreed to pay, at most amount, and what it paid so far.
  "approved_amount" bigint constraint bsb_warranty_claims_check check ("approved_amount" is null or "approved_amount" >= 0 and "approved_amount" <= "amount"),
  "received_amount" bigint not null default 0 constraint bsb_warranty_claims_received_amount_check check ("received_amount" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  -- A claim names the supplier, the manufacturer, or both.
  constraint bsb_warranty_claims_check1 check ("supplier_id" is not null or nullif(btrim("manufacturer"), '') is not null),
  constraint bsb_warranty_claims_check2 check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_warranty_claims_check3 check ("received_amount" <= coalesce("approved_amount", 0)),
  unique ("tenant_id", "id")
);
create index "bsb_warranty_claims_asset_idx" on "better_supabase"."warranty_claims" ("tenant_id", "asset_id") where "asset_id" is not null;
create index "bsb_warranty_claims_status_idx" on "better_supabase"."warranty_claims" ("tenant_id", "status");
create index "bsb_warranty_claims_source_idx" on "better_supabase"."warranty_claims" ("tenant_id", "source_type", "source_id") where "source_id" is not null;
alter table "better_supabase"."warranty_claims" enable row level security;
revoke all on "better_supabase"."warranty_claims" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claims" to authenticated;
grant all on "better_supabase"."warranty_claims" to service_role;
create policy bsb_warranty_claims_read on "better_supabase"."warranty_claims"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- One item a claim asks for: a part (with the serial of the part replaced),
-- labour or another cost, in the claim's currency.
create table "better_supabase"."warranty_claim_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "position" integer not null default 0,
  "kind" text not null constraint bsb_warranty_claim_lines_kind_check check ("kind" in ('part', 'labour', 'other')),
  "description" text not null constraint bsb_warranty_claim_lines_description_check check (char_length("description") >= 1 and char_length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_warranty_claim_lines_quantity_check check ("quantity" > 0),
  "amount" bigint not null constraint bsb_warranty_claim_lines_amount_check check ("amount" >= 0),
  "serial" text constraint bsb_warranty_claim_lines_serial_check check ("serial" is null or char_length("serial") >= 1 and char_length("serial") <= 120),
  -- A labour line names the manufacturer's labour-time code and the minutes it allows.
  "labour_code" text constraint bsb_warranty_claim_lines_labour_code_check check ("labour_code" is null or char_length("labour_code") >= 1 and char_length("labour_code") <= 40),
  "labour_minutes" integer constraint bsb_warranty_claim_lines_labour_minutes_check check ("labour_minutes" is null or "labour_minutes" >= 0),
  constraint bsb_warranty_claim_lines_check check ("kind" = 'labour' or ("labour_code" is null and "labour_minutes" is null)),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_lines_claim_idx" on "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position");
create index "bsb_warranty_claims_lines_serial_idx" on "better_supabase"."warranty_claim_lines" ("tenant_id", "serial") where "serial" is not null;
alter table "better_supabase"."warranty_claim_lines" enable row level security;
revoke all on "better_supabase"."warranty_claim_lines" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_lines" to authenticated;
grant all on "better_supabase"."warranty_claim_lines" to service_role;
create policy bsb_warranty_claims_lines_read on "better_supabase"."warranty_claim_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- What the manufacturer reported back on a submitted claim.
create table "better_supabase"."warranty_claim_feedback" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "status" text not null constraint bsb_warranty_claim_feedback_status_check check ("status" in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid')),
  "message" text constraint bsb_warranty_claim_feedback_message_check check ("message" is null or char_length("message") >= 1 and char_length("message") <= 2000),
  "reference" text constraint bsb_warranty_claim_feedback_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  "recorded_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_feedback_claim_idx" on "better_supabase"."warranty_claim_feedback" ("tenant_id", "claim_id", "created_at");
alter table "better_supabase"."warranty_claim_feedback" enable row level security;
revoke all on "better_supabase"."warranty_claim_feedback" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_feedback" to authenticated;
grant all on "better_supabase"."warranty_claim_feedback" to service_role;
create policy bsb_warranty_claims_feedback_read on "better_supabase"."warranty_claim_feedback"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- An amount the manufacturer paid, credited back onto the record the claim
-- came from, such as the work order that carried the repair.
create table "better_supabase"."warranty_claim_credits" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "source_type" text not null constraint bsb_warranty_claim_credits_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text not null,
  "amount" bigint not null constraint bsb_warranty_claim_credits_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_warranty_claim_credits_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "note" text constraint bsb_warranty_claim_credits_note_check check ("note" is null or char_length("note") >= 1 and char_length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_credits_claim_idx" on "better_supabase"."warranty_claim_credits" ("tenant_id", "claim_id");
create index "bsb_warranty_claims_credits_source_idx" on "better_supabase"."warranty_claim_credits" ("tenant_id", "source_type", "source_id");
alter table "better_supabase"."warranty_claim_credits" enable row level security;
revoke all on "better_supabase"."warranty_claim_credits" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_credits" to authenticated;
grant all on "better_supabase"."warranty_claim_credits" to service_role;
create policy bsb_warranty_claims_credits_read on "better_supabase"."warranty_claim_credits"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- A draft claim for an asset, covered for amount in currency's minor units.
-- supplierId or manufacturer is required. Needs warranty.write.
create or replace function "better_supabase"."create_warranty_claim"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_title text;
  v_asset text;
  v_supplier text;
  v_manufacturer text;
  v_amount text;
  v_currency text;
  v_reference text;
  v_source_type text;
  v_source_id text;
  v_lines jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_warranty_claim.tenant is not null and coalesce(better_supabase.can('tenant', create_warranty_claim.tenant, 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if jsonb_typeof(create_warranty_claim.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  v_title := btrim(create_warranty_claim.input ->> 'title');
  v_asset := nullif(create_warranty_claim.input ->> 'assetId', '');
  v_supplier := nullif(create_warranty_claim.input ->> 'supplierId', '');
  v_manufacturer := nullif(btrim(create_warranty_claim.input ->> 'manufacturer'), '');
  v_amount := create_warranty_claim.input ->> 'amount';
  v_currency := upper(btrim(create_warranty_claim.input ->> 'currency'));
  v_reference := nullif(btrim(create_warranty_claim.input ->> 'reference'), '');
  v_source_type := nullif(create_warranty_claim.input #>> '{source,type}', '');
  v_source_id := nullif(create_warranty_claim.input #>> '{source,id}', '');
  v_lines := create_warranty_claim.input -> 'lines';
  if v_amount is null and v_lines is not null then
    v_amount := '0';
  end if;
  if v_title is null or char_length(v_title) not between 1 and 200 then
    raise exception 'title must be 1 to 200 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_asset is not null and v_asset !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is not null and v_supplier !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'supplierId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is null and v_manufacturer is null then
    raise exception 'a claim names a supplier or a manufacturer' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_amount is null or v_amount !~ '^[0-9]+$' then
    raise exception 'amount is minor units, as digits' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is an ISO 4217 code' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if (v_source_type is null) <> (v_source_id is null) or v_source_type !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'source is { type, id } with a lowercase type' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if char_length(v_reference) > 120 then
    raise exception 'reference is at most 120 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  insert into "better_supabase"."warranty_claims" (
    "tenant_id", "title", "supplier_id", "manufacturer", "asset_id",
    "amount", "currency", "reference", "source_type", "source_id", "created_by"
  ) values (
    create_warranty_claim.tenant, v_title, v_supplier::uuid, v_manufacturer, v_asset::uuid,
    v_amount::bigint, v_currency, v_reference, v_source_type, v_source_id, auth.uid()
  ) returning * into v_row;
  if v_lines is not null then
    if jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(v_lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
    update "better_supabase"."warranty_claims" x set "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0)
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  perform "better_supabase".emit_event(
    'warranty_claim.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'assetId', v_row."asset_id", 'status', v_row."status"),
    'warranty-claims/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/warranty'
  );
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) to authenticated, service_role;

-- draft -> submitted. Needs warranty.write.
create or replace function "better_supabase"."submit_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = submit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  update "better_supabase"."warranty_claims" x set "status" = 'submitted', "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'warranty_claim.submitted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'assetId', v_row."asset_id", 'status', v_row."status"),
    'warranty-claims/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/warranty'
  );
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."submit_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."submit_warranty_claim"(uuid) to authenticated, service_role;

-- submitted -> approved or denied, then either -> closed.
-- Approving or denying stores the decision. Needs warranty.decide.
-- The state machine allows the same edges when it is installed.
create or replace function "better_supabase"."decide_warranty_claim"(claim_id uuid, next_status text, decision text, approved_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_decision text := nullif(btrim(decide_warranty_claim.decision), '');
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = decide_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if not (
    (v_row."status" = 'submitted' and decide_warranty_claim.next_status in ('approved', 'denied'))
    or (v_row."status" in ('approved', 'denied') and decide_warranty_claim.next_status = 'closed')
  ) then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if decide_warranty_claim.next_status in ('approved', 'denied') and v_decision is null then
    raise exception 'a decision says why the claim was approved or denied' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if decide_warranty_claim.approved_amount is not null and (
    decide_warranty_claim.next_status <> 'approved'
    or decide_warranty_claim.approved_amount not between 0 and v_row."amount"
  ) then
    raise exception 'an approved amount comes with approved and is at most the claimed amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "status" = decide_warranty_claim.next_status,
    "decision" = case when decide_warranty_claim.next_status in ('approved', 'denied') then v_decision else x."decision" end,
    "decided_at" = case when decide_warranty_claim.next_status in ('approved', 'denied') then now() else x."decided_at" end,
    "decided_by" = case when decide_warranty_claim.next_status in ('approved', 'denied') then auth.uid() else x."decided_by" end,
    "approved_amount" = case decide_warranty_claim.next_status
      when 'approved' then coalesce(decide_warranty_claim.approved_amount, x."amount")
      when 'denied' then 0
      else x."approved_amount"
    end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'closed' then
    perform "better_supabase".emit_event(
    'warranty_claim.closed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'assetId', v_row."asset_id", 'status', v_row."status"),
    'warranty-claims/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/warranty'
  );
  else
    perform "better_supabase".emit_event(
    'warranty_claim.decided',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'assetId', v_row."asset_id", 'status', v_row."status", 'decision', v_row."decision"),
    'warranty-claims/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/warranty'
  );
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) from public, anon;
grant execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) to authenticated, service_role;

-- Replaces a draft claim's lines; amount becomes their total. Needs
-- warranty.write.
create or replace function "better_supabase"."set_warranty_claim_lines"(claim_id uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = set_warranty_claim_lines.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if jsonb_typeof(set_warranty_claim_lines.lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(set_warranty_claim_lines.lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  update "better_supabase"."warranty_claims" x set
    "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) to authenticated, service_role;

-- Books an amount the supplier paid or credited on an approved claim. The
-- total received can't pass the approved amount. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_claim_receipt"(claim_id uuid, amount bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_claim_receipt.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" not in ('approved', 'closed') or v_row."approved_amount" is null then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_claim_receipt.amount is null or record_warranty_claim_receipt.amount <= 0
      or v_row."received_amount" + record_warranty_claim_receipt.amount > v_row."approved_amount" then
    raise exception 'a receipt is above 0 and the total stays within the approved amount' using errcode = '22023', hint = 'WARRANTY_RECEIPT_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "received_amount" = x."received_amount" + record_warranty_claim_receipt.amount,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'warranty_claim.received',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'assetId', v_row."asset_id", 'status', v_row."status", 'amount', record_warranty_claim_receipt.amount::text, 'receivedAmount', v_row."received_amount"::text),
    'warranty-claims/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/warranty'
  );
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) from public, anon;
grant execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) to authenticated, service_role;


-- Files what the manufacturer reported back on a submitted claim: status is
-- one of received, in_review, more_information, accepted, rejected, paid. A reference, such as
-- the manufacturer's claim number, replaces the claim's. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_feedback"(claim_id uuid, status text, message text default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_message text := nullif(btrim(record_warranty_feedback.message), '');
  v_reference text := nullif(btrim(record_warranty_feedback.reference), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_feedback.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_feedback.status is null or record_warranty_feedback.status not in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid') then
    raise exception 'feedback status is one of received, in_review, more_information, accepted, rejected, paid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_feedback" ("tenant_id", "claim_id", "status", "message", "reference", "recorded_by", "created_at")
    values (v_row."tenant_id", v_row."id", record_warranty_feedback.status, v_message, v_reference, auth.uid(), clock_timestamp());
    update "better_supabase"."warranty_claims" x set "reference" = coalesce(v_reference, x."reference"), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  exception when check_violation then
    raise exception 'a message is 1 to 2000 characters and a reference 1 to 120' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  perform "better_supabase".emit_event(
    'warranty_claim.feedback_added',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'assetId', v_row."asset_id", 'status', v_row."status", 'feedbackStatus', record_warranty_feedback.status),
    'warranty-claims/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/warranty'
  );
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) to authenticated, service_role;

-- Books an amount back onto the record the claim came from, such as its work
-- order. The claim needs a source, and the credits can't pass what the
-- manufacturer paid. Needs warranty.decide.
create or replace function "better_supabase"."credit_warranty_claim"(claim_id uuid, amount bigint, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_note text := nullif(btrim(credit_warranty_claim.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = credit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."source_id" is null then
    raise exception 'a credit goes back onto the record the claim came from; the claim has no source' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if credit_warranty_claim.amount is null or credit_warranty_claim.amount <= 0
      or coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0) + credit_warranty_claim.amount > v_row."received_amount" then
    raise exception 'a credit is above 0 and the credits stay within what the manufacturer paid' using errcode = '22023', hint = 'WARRANTY_CREDIT_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_credits" ("tenant_id", "claim_id", "source_type", "source_id", "amount", "currency", "note", "created_by")
    values (v_row."tenant_id", v_row."id", v_row."source_type", v_row."source_id", credit_warranty_claim.amount, v_row."currency", v_note, auth.uid());
  exception when check_violation then
    raise exception 'a note is 1 to 500 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  perform "better_supabase".emit_event(
    'warranty_claim.credited',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'title', v_row."title", 'assetId', v_row."asset_id", 'status', v_row."status", 'amount', credit_warranty_claim.amount::text, 'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text, 'sourceType', v_row."source_type", 'sourceId', v_row."source_id"),
    'warranty-claims/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/warranty'
  );
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) from public, anon;
grant execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) to authenticated, service_role;

-- The credits booked back onto one record, such as a work order, oldest
-- first. Needs warranty.read.
create or replace function "better_supabase"."list_warranty_credits"(tenant uuid, source_type text, source_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_credits.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_credits.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', k."id", 'claimId', k."claim_id", 'sourceType', k."source_type", 'sourceId', k."source_id", 'amount', k."amount"::text, 'currency', k."currency", 'note', k."note", 'createdAt', k."created_at") order by k."created_at", k."id")
    from "better_supabase"."warranty_claim_credits" k
    where k."tenant_id" = list_warranty_credits.tenant and k."source_type" = list_warranty_credits.source_type and k."source_id" = list_warranty_credits.source_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) to authenticated, service_role;


-- A claim by id. Needs warranty.read.
create or replace function "better_supabase"."get_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = get_warranty_claim.claim_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."get_warranty_claim"(uuid) to authenticated, service_role;

-- Claims of an organization, newest first. filters is { status, assetId (each a
-- value or a list of them), sort, direction, facet, count, limit, after,
-- paged, total, totalCap } (ADR 0749).
-- Needs warranty.read.
create or replace function "better_supabase"."list_warranty_claims"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_warranty_claims.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_claims.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_claims.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'status') = 'array' then v_filters -> 'status' else jsonb_build_array(v_filters -> 'status') end) s
    where s not in ('draft', 'submitted', 'approved', 'denied', 'closed')
  ) then
    raise exception 'status is not a warranty status' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'assetId') = 'array' then v_filters -> 'assetId' else jsonb_build_array(v_filters -> 'assetId') end) s
    where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  ) then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'WARRANTY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
      select 1 from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'amount') then
    raise exception 'sort is one of createdAt, amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."amount", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."amount" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (
          x."amount" <= (v_after ->> 0)::bigint
          and (
            (x."amount" < (v_after ->> 0)::bigint)
            or (x."amount" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."amount" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) to authenticated, service_role;


-- B12: warranty claim lines approved amount, coverage decision link, invoice_warranty_claim
alter table "better_supabase"."warranty_claim_lines"
  add column approved_amount numeric,
  add column coverage_decision_id uuid,
  add column source_type text,
  add column source_id uuid;

alter table "better_supabase"."warranty_claims"
  add column supplier_invoice_id uuid;

create or replace function "better_supabase"."invoice_warranty_claim"(
  claim uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row "better_supabase"."warranty_claims"%rowtype;
  _approved numeric;
begin
  select * into _row from "better_supabase"."warranty_claims" where id = claim;
  if not found then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.read'), false)) then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.write'), false)) then
    raise exception 'not allowed to invoice warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  select coalesce(sum(coalesce(approved_amount, amount, 0)), 0) into _approved
  from "better_supabase"."warranty_claim_lines"
  where claim_id = claim;
  return jsonb_build_object(
    'claimId', claim,
    'approvedAmount', _approved,
    'supplierInvoiceId', _row.supplier_invoice_id
  );
end;
$$;
create trigger bsb_transition_warranty_claim before insert or update of "status" on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_transition_warranty_claim();
create trigger bsb_insert_status_warranty_claim before insert on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_insert_status_warranty_claim();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claims" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claims" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claims" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claims" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_feedback" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_feedback" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_credits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_credits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_credits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_credits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."warranty_claims"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.warranty_claims deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"warranty_claim","event_prefix":"warranty_claim"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block-data warranty
-- @bsb-hash sha256:f11159a06fcec26c962185d484ef4eeef74da44d79c26701a0fff694ecbc7990
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('warranty', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block warranty@2 managed
-- @bsb-hash sha256:893effaa76ea9e3b59511c847d6fbcb23a1b5a4eeb9cefb6e2679e7dc0d8d869
-- Warranty claims, for an asset or for a part or purchase without one: the supplier or manufacturer, part and labour lines with serials, the covered and approved amounts, receipts, a status, a decision and attachments on the claim.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Warranty claims: a supplier or manufacturer, an optional asset, a covered amount and
-- a decision. Status moves draft, submitted, approved or denied, then closed.

create table "app_private"."warranty_claims" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_warranty_claims_title_check check (char_length("title") >= 1 and char_length("title") <= 200),
  "supplier_id" uuid,
  "manufacturer" text,
  "asset_id" uuid,
  "amount" bigint not null constraint bsb_warranty_claims_amount_check check ("amount" >= 0),
  "currency" text not null constraint bsb_warranty_claims_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'draft' constraint bsb_warranty_claims_status_check check ("status" in ('draft', 'submitted', 'approved', 'denied', 'closed')),
  "decision" text,
  "decided_at" timestamptz,
  "decided_by" uuid,
  -- The supplier's return or RMA number.
  "reference" text constraint bsb_warranty_claims_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  -- The record the claim came from, such as the work order that replaced the part.
  "source_type" text constraint bsb_warranty_claims_source_type_check check ("source_type" is null or "source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text,
  -- What the supplier agreed to pay, at most amount, and what it paid so far.
  "approved_amount" bigint constraint bsb_warranty_claims_check check ("approved_amount" is null or "approved_amount" >= 0 and "approved_amount" <= "amount"),
  "received_amount" bigint not null default 0 constraint bsb_warranty_claims_received_amount_check check ("received_amount" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  -- A claim names the supplier, the manufacturer, or both.
  constraint bsb_warranty_claims_check1 check ("supplier_id" is not null or nullif(btrim("manufacturer"), '') is not null),
  constraint bsb_warranty_claims_check2 check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_warranty_claims_check3 check ("received_amount" <= coalesce("approved_amount", 0)),
  unique ("tenant_id", "id")
);
create index "bsb_warranty_claims_asset_idx" on "app_private"."warranty_claims" ("tenant_id", "asset_id") where "asset_id" is not null;
create index "bsb_warranty_claims_status_idx" on "app_private"."warranty_claims" ("tenant_id", "status");
create index "bsb_warranty_claims_source_idx" on "app_private"."warranty_claims" ("tenant_id", "source_type", "source_id") where "source_id" is not null;
alter table "app_private"."warranty_claims" enable row level security;
revoke all on "app_private"."warranty_claims" from public, anon, authenticated;
grant select on "app_private"."warranty_claims" to authenticated;
grant all on "app_private"."warranty_claims" to service_role;
create policy bsb_warranty_claims_read on "app_private"."warranty_claims"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- One item a claim asks for: a part (with the serial of the part replaced),
-- labour or another cost, in the claim's currency.
create table "app_private"."warranty_claim_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "position" integer not null default 0,
  "kind" text not null constraint bsb_warranty_claim_lines_kind_check check ("kind" in ('part', 'labour', 'other')),
  "description" text not null constraint bsb_warranty_claim_lines_description_check check (char_length("description") >= 1 and char_length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_warranty_claim_lines_quantity_check check ("quantity" > 0),
  "amount" bigint not null constraint bsb_warranty_claim_lines_amount_check check ("amount" >= 0),
  "serial" text constraint bsb_warranty_claim_lines_serial_check check ("serial" is null or char_length("serial") >= 1 and char_length("serial") <= 120),
  -- A labour line names the manufacturer's labour-time code and the minutes it allows.
  "labour_code" text constraint bsb_warranty_claim_lines_labour_code_check check ("labour_code" is null or char_length("labour_code") >= 1 and char_length("labour_code") <= 40),
  "labour_minutes" integer constraint bsb_warranty_claim_lines_labour_minutes_check check ("labour_minutes" is null or "labour_minutes" >= 0),
  constraint bsb_warranty_claim_lines_check check ("kind" = 'labour' or ("labour_code" is null and "labour_minutes" is null)),
  foreign key ("tenant_id", "claim_id") references "app_private"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_lines_claim_idx" on "app_private"."warranty_claim_lines" ("tenant_id", "claim_id", "position");
create index "bsb_warranty_claims_lines_serial_idx" on "app_private"."warranty_claim_lines" ("tenant_id", "serial") where "serial" is not null;
alter table "app_private"."warranty_claim_lines" enable row level security;
revoke all on "app_private"."warranty_claim_lines" from public, anon, authenticated;
grant select on "app_private"."warranty_claim_lines" to authenticated;
grant all on "app_private"."warranty_claim_lines" to service_role;
create policy bsb_warranty_claims_lines_read on "app_private"."warranty_claim_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- What the manufacturer reported back on a submitted claim.
create table "app_private"."warranty_claim_feedback" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "status" text not null constraint bsb_warranty_claim_feedback_status_check check ("status" in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid')),
  "message" text constraint bsb_warranty_claim_feedback_message_check check ("message" is null or char_length("message") >= 1 and char_length("message") <= 2000),
  "reference" text constraint bsb_warranty_claim_feedback_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  "recorded_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "claim_id") references "app_private"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_feedback_claim_idx" on "app_private"."warranty_claim_feedback" ("tenant_id", "claim_id", "created_at");
alter table "app_private"."warranty_claim_feedback" enable row level security;
revoke all on "app_private"."warranty_claim_feedback" from public, anon, authenticated;
grant select on "app_private"."warranty_claim_feedback" to authenticated;
grant all on "app_private"."warranty_claim_feedback" to service_role;
create policy bsb_warranty_claims_feedback_read on "app_private"."warranty_claim_feedback"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- An amount the manufacturer paid, credited back onto the record the claim
-- came from, such as the work order that carried the repair.
create table "app_private"."warranty_claim_credits" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "source_type" text not null constraint bsb_warranty_claim_credits_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text not null,
  "amount" bigint not null constraint bsb_warranty_claim_credits_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_warranty_claim_credits_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "note" text constraint bsb_warranty_claim_credits_note_check check ("note" is null or char_length("note") >= 1 and char_length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "claim_id") references "app_private"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_credits_claim_idx" on "app_private"."warranty_claim_credits" ("tenant_id", "claim_id");
create index "bsb_warranty_claims_credits_source_idx" on "app_private"."warranty_claim_credits" ("tenant_id", "source_type", "source_id");
alter table "app_private"."warranty_claim_credits" enable row level security;
revoke all on "app_private"."warranty_claim_credits" from public, anon, authenticated;
grant select on "app_private"."warranty_claim_credits" to authenticated;
grant all on "app_private"."warranty_claim_credits" to service_role;
create policy bsb_warranty_claims_credits_read on "app_private"."warranty_claim_credits"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- A draft claim for an asset, covered for amount in currency's minor units.
-- supplierId or manufacturer is required. Needs warranty.write.
create or replace function "app_private"."create_warranty_claim"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."warranty_claims";
  v_title text;
  v_asset text;
  v_supplier text;
  v_manufacturer text;
  v_amount text;
  v_currency text;
  v_reference text;
  v_source_type text;
  v_source_id text;
  v_lines jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_warranty_claim.tenant is not null and coalesce(better_supabase.can('tenant', create_warranty_claim.tenant, 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if jsonb_typeof(create_warranty_claim.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  v_title := btrim(create_warranty_claim.input ->> 'title');
  v_asset := nullif(create_warranty_claim.input ->> 'assetId', '');
  v_supplier := nullif(create_warranty_claim.input ->> 'supplierId', '');
  v_manufacturer := nullif(btrim(create_warranty_claim.input ->> 'manufacturer'), '');
  v_amount := create_warranty_claim.input ->> 'amount';
  v_currency := upper(btrim(create_warranty_claim.input ->> 'currency'));
  v_reference := nullif(btrim(create_warranty_claim.input ->> 'reference'), '');
  v_source_type := nullif(create_warranty_claim.input #>> '{source,type}', '');
  v_source_id := nullif(create_warranty_claim.input #>> '{source,id}', '');
  v_lines := create_warranty_claim.input -> 'lines';
  if v_amount is null and v_lines is not null then
    v_amount := '0';
  end if;
  if v_title is null or char_length(v_title) not between 1 and 200 then
    raise exception 'title must be 1 to 200 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_asset is not null and v_asset !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is not null and v_supplier !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'supplierId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is null and v_manufacturer is null then
    raise exception 'a claim names a supplier or a manufacturer' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_amount is null or v_amount !~ '^[0-9]+$' then
    raise exception 'amount is minor units, as digits' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is an ISO 4217 code' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if (v_source_type is null) <> (v_source_id is null) or v_source_type !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'source is { type, id } with a lowercase type' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if char_length(v_reference) > 120 then
    raise exception 'reference is at most 120 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  insert into "app_private"."warranty_claims" (
    "tenant_id", "title", "supplier_id", "manufacturer", "asset_id",
    "amount", "currency", "reference", "source_type", "source_id", "created_by"
  ) values (
    create_warranty_claim.tenant, v_title, v_supplier::uuid, v_manufacturer, v_asset::uuid,
    v_amount::bigint, v_currency, v_reference, v_source_type, v_source_id, auth.uid()
  ) returning * into v_row;
  if v_lines is not null then
    if jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "app_private"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(v_lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
    update "app_private"."warranty_claims" x set "amount" = coalesce((select sum(l."amount") from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0)
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."create_warranty_claim"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."create_warranty_claim"(uuid, jsonb) to authenticated, service_role;

-- draft -> submitted. Needs warranty.write.
create or replace function "app_private"."submit_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."warranty_claims" x where x."id" = submit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  update "app_private"."warranty_claims" x set "status" = 'submitted', "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."submit_warranty_claim"(uuid) from public, anon;
grant execute on function "app_private"."submit_warranty_claim"(uuid) to authenticated, service_role;

-- submitted -> approved or denied, then either -> closed.
-- Approving or denying stores the decision. Needs warranty.decide.
-- The state machine allows the same edges when it is installed.
create or replace function "app_private"."decide_warranty_claim"(claim_id uuid, next_status text, decision text, approved_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."warranty_claims";
  v_decision text := nullif(btrim(decide_warranty_claim.decision), '');
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."warranty_claims" x where x."id" = decide_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if not (
    (v_row."status" = 'submitted' and decide_warranty_claim.next_status in ('approved', 'denied'))
    or (v_row."status" in ('approved', 'denied') and decide_warranty_claim.next_status = 'closed')
  ) then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if decide_warranty_claim.next_status in ('approved', 'denied') and v_decision is null then
    raise exception 'a decision says why the claim was approved or denied' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if decide_warranty_claim.approved_amount is not null and (
    decide_warranty_claim.next_status <> 'approved'
    or decide_warranty_claim.approved_amount not between 0 and v_row."amount"
  ) then
    raise exception 'an approved amount comes with approved and is at most the claimed amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  update "app_private"."warranty_claims" x set
    "status" = decide_warranty_claim.next_status,
    "decision" = case when decide_warranty_claim.next_status in ('approved', 'denied') then v_decision else x."decision" end,
    "decided_at" = case when decide_warranty_claim.next_status in ('approved', 'denied') then now() else x."decided_at" end,
    "decided_by" = case when decide_warranty_claim.next_status in ('approved', 'denied') then auth.uid() else x."decided_by" end,
    "approved_amount" = case decide_warranty_claim.next_status
      when 'approved' then coalesce(decide_warranty_claim.approved_amount, x."amount")
      when 'denied' then 0
      else x."approved_amount"
    end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'closed' then
    null;
  else
    null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."decide_warranty_claim"(uuid, text, text, bigint) from public, anon;
grant execute on function "app_private"."decide_warranty_claim"(uuid, text, text, bigint) to authenticated, service_role;

-- Replaces a draft claim's lines; amount becomes their total. Needs
-- warranty.write.
create or replace function "app_private"."set_warranty_claim_lines"(claim_id uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."warranty_claims" x where x."id" = set_warranty_claim_lines.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if jsonb_typeof(set_warranty_claim_lines.lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "app_private"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(set_warranty_claim_lines.lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  update "app_private"."warranty_claims" x set
    "amount" = coalesce((select sum(l."amount") from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."set_warranty_claim_lines"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."set_warranty_claim_lines"(uuid, jsonb) to authenticated, service_role;

-- Books an amount the supplier paid or credited on an approved claim. The
-- total received can't pass the approved amount. Needs warranty.decide.
create or replace function "app_private"."record_warranty_claim_receipt"(claim_id uuid, amount bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."warranty_claims" x where x."id" = record_warranty_claim_receipt.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" not in ('approved', 'closed') or v_row."approved_amount" is null then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_claim_receipt.amount is null or record_warranty_claim_receipt.amount <= 0
      or v_row."received_amount" + record_warranty_claim_receipt.amount > v_row."approved_amount" then
    raise exception 'a receipt is above 0 and the total stays within the approved amount' using errcode = '22023', hint = 'WARRANTY_RECEIPT_INVALID';
  end if;
  update "app_private"."warranty_claims" x set
    "received_amount" = x."received_amount" + record_warranty_claim_receipt.amount,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."record_warranty_claim_receipt"(uuid, bigint) from public, anon;
grant execute on function "app_private"."record_warranty_claim_receipt"(uuid, bigint) to authenticated, service_role;


-- Files what the manufacturer reported back on a submitted claim: status is
-- one of received, in_review, more_information, accepted, rejected, paid. A reference, such as
-- the manufacturer's claim number, replaces the claim's. Needs warranty.decide.
create or replace function "app_private"."record_warranty_feedback"(claim_id uuid, status text, message text default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."warranty_claims";
  v_message text := nullif(btrim(record_warranty_feedback.message), '');
  v_reference text := nullif(btrim(record_warranty_feedback.reference), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."warranty_claims" x where x."id" = record_warranty_feedback.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_feedback.status is null or record_warranty_feedback.status not in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid') then
    raise exception 'feedback status is one of received, in_review, more_information, accepted, rejected, paid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  begin
    insert into "app_private"."warranty_claim_feedback" ("tenant_id", "claim_id", "status", "message", "reference", "recorded_by", "created_at")
    values (v_row."tenant_id", v_row."id", record_warranty_feedback.status, v_message, v_reference, auth.uid(), clock_timestamp());
    update "app_private"."warranty_claims" x set "reference" = coalesce(v_reference, x."reference"), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  exception when check_violation then
    raise exception 'a message is 1 to 2000 characters and a reference 1 to 120' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."record_warranty_feedback"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."record_warranty_feedback"(uuid, text, text, text) to authenticated, service_role;

-- Books an amount back onto the record the claim came from, such as its work
-- order. The claim needs a source, and the credits can't pass what the
-- manufacturer paid. Needs warranty.decide.
create or replace function "app_private"."credit_warranty_claim"(claim_id uuid, amount bigint, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."warranty_claims";
  v_note text := nullif(btrim(credit_warranty_claim.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."warranty_claims" x where x."id" = credit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."source_id" is null then
    raise exception 'a credit goes back onto the record the claim came from; the claim has no source' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if credit_warranty_claim.amount is null or credit_warranty_claim.amount <= 0
      or coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0) + credit_warranty_claim.amount > v_row."received_amount" then
    raise exception 'a credit is above 0 and the credits stay within what the manufacturer paid' using errcode = '22023', hint = 'WARRANTY_CREDIT_INVALID';
  end if;
  begin
    insert into "app_private"."warranty_claim_credits" ("tenant_id", "claim_id", "source_type", "source_id", "amount", "currency", "note", "created_by")
    values (v_row."tenant_id", v_row."id", v_row."source_type", v_row."source_id", credit_warranty_claim.amount, v_row."currency", v_note, auth.uid());
  exception when check_violation then
    raise exception 'a note is 1 to 500 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."credit_warranty_claim"(uuid, bigint, text) from public, anon;
grant execute on function "app_private"."credit_warranty_claim"(uuid, bigint, text) to authenticated, service_role;

-- The credits booked back onto one record, such as a work order, oldest
-- first. Needs warranty.read.
create or replace function "app_private"."list_warranty_credits"(tenant uuid, source_type text, source_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_credits.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_credits.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', k."id", 'claimId', k."claim_id", 'sourceType', k."source_type", 'sourceId', k."source_id", 'amount', k."amount"::text, 'currency', k."currency", 'note', k."note", 'createdAt', k."created_at") order by k."created_at", k."id")
    from "app_private"."warranty_claim_credits" k
    where k."tenant_id" = list_warranty_credits.tenant and k."source_type" = list_warranty_credits.source_type and k."source_id" = list_warranty_credits.source_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_warranty_credits"(uuid, text, text) from public, anon;
grant execute on function "app_private"."list_warranty_credits"(uuid, text, text) to authenticated, service_role;


-- A claim by id. Needs warranty.read.
create or replace function "app_private"."get_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."warranty_claims";
begin
  select * into v_row from "app_private"."warranty_claims" x where x."id" = get_warranty_claim.claim_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."get_warranty_claim"(uuid) from public, anon;
grant execute on function "app_private"."get_warranty_claim"(uuid) to authenticated, service_role;

-- Claims of an organization, newest first. filters is { status, assetId (each a
-- value or a list of them), sort, direction, facet, count, limit, after,
-- paged, total, totalCap } (ADR 0749).
-- Needs warranty.read.
create or replace function "app_private"."list_warranty_claims"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_warranty_claims.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_claims.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_claims.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'status') = 'array' then v_filters -> 'status' else jsonb_build_array(v_filters -> 'status') end) s
    where s not in ('draft', 'submitted', 'approved', 'denied', 'closed')
  ) then
    raise exception 'status is not a warranty status' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'assetId') = 'array' then v_filters -> 'assetId' else jsonb_build_array(v_filters -> 'assetId') end) s
    where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  ) then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'WARRANTY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
      select 1 from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'amount') then
    raise exception 'sort is one of createdAt, amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."amount", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."amount" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "app_private"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "app_private"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "app_private"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (
          x."amount" <= (v_after ->> 0)::bigint
          and (
            (x."amount" < (v_after ->> 0)::bigint)
            or (x."amount" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."amount" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_warranty_claims"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_warranty_claims"(uuid, jsonb) to authenticated, service_role;


-- B12: warranty claim lines approved amount, coverage decision link, invoice_warranty_claim
alter table "app_private"."warranty_claim_lines"
  add column approved_amount numeric,
  add column coverage_decision_id uuid,
  add column source_type text,
  add column source_id uuid;

alter table "app_private"."warranty_claims"
  add column supplier_invoice_id uuid;

create or replace function "app_private"."invoice_warranty_claim"(
  claim uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row "app_private"."warranty_claims"%rowtype;
  _approved numeric;
begin
  select * into _row from "app_private"."warranty_claims" where id = claim;
  if not found then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.read'), false)) then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.write'), false)) then
    raise exception 'not allowed to invoice warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  select coalesce(sum(coalesce(approved_amount, amount, 0)), 0) into _approved
  from "app_private"."warranty_claim_lines"
  where claim_id = claim;
  return jsonb_build_object(
    'claimId', claim,
    'approvedAmount', _approved,
    'supplierInvoiceId', _row.supplier_invoice_id
  );
end;
$$;
create trigger bsb_transition_warranty_claim before insert or update of "status" on "app_private"."warranty_claims"
for each row execute function better_supabase.bsb_transition_warranty_claim();
create trigger bsb_insert_status_warranty_claim before insert on "app_private"."warranty_claims"
for each row execute function better_supabase.bsb_insert_status_warranty_claim();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."warranty_claims" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."warranty_claims" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."warranty_claims" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."warranty_claims" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."warranty_claim_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."warranty_claim_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."warranty_claim_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."warranty_claim_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."warranty_claim_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."warranty_claim_feedback" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."warranty_claim_feedback" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."warranty_claim_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."warranty_claim_credits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."warranty_claim_credits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."warranty_claim_credits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."warranty_claim_credits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."warranty_claims"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block-data warranty
-- @bsb-hash sha256:f11159a06fcec26c962185d484ef4eeef74da44d79c26701a0fff694ecbc7990
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('warranty', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block warranty@2 managed
-- @bsb-hash sha256:a4a55791b264487104bf1774f614ad59c46c66eb18eec1ecb40632df18c314e2
-- Warranty claims, for an asset or for a part or purchase without one: the supplier or manufacturer, part and labour lines with serials, the covered and approved amounts, receipts, a status, a decision and attachments on the claim.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Warranty claims: a supplier or manufacturer, an optional asset, a covered amount and
-- a decision. Status moves draft, submitted, approved or denied, then closed.

create table "better_supabase"."warranty_claims" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "title" text not null constraint bsb_warranty_claims_title_check check (char_length("title") >= 1 and char_length("title") <= 200),
  "supplier_id" uuid,
  "manufacturer" text,
  "asset_id" uuid,
  "amount" bigint not null constraint bsb_warranty_claims_amount_check check ("amount" >= 0),
  "currency" text not null constraint bsb_warranty_claims_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'draft' constraint bsb_warranty_claims_status_check check ("status" in ('draft', 'submitted', 'approved', 'denied', 'closed')),
  "decision" text,
  "decided_at" timestamptz,
  "decided_by" uuid,
  -- The supplier's return or RMA number.
  "reference" text constraint bsb_warranty_claims_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  -- The record the claim came from, such as the work order that replaced the part.
  "source_type" text constraint bsb_warranty_claims_source_type_check check ("source_type" is null or "source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text,
  -- What the supplier agreed to pay, at most amount, and what it paid so far.
  "approved_amount" bigint constraint bsb_warranty_claims_check check ("approved_amount" is null or "approved_amount" >= 0 and "approved_amount" <= "amount"),
  "received_amount" bigint not null default 0 constraint bsb_warranty_claims_received_amount_check check ("received_amount" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  -- A claim names the supplier, the manufacturer, or both.
  constraint bsb_warranty_claims_check1 check ("supplier_id" is not null or nullif(btrim("manufacturer"), '') is not null),
  constraint bsb_warranty_claims_check2 check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_warranty_claims_check3 check ("received_amount" <= coalesce("approved_amount", 0)),
  unique ("tenant_id", "id")
);
create index "bsb_warranty_claims_asset_idx" on "better_supabase"."warranty_claims" ("tenant_id", "asset_id") where "asset_id" is not null;
create index "bsb_warranty_claims_status_idx" on "better_supabase"."warranty_claims" ("tenant_id", "status");
create index "bsb_warranty_claims_source_idx" on "better_supabase"."warranty_claims" ("tenant_id", "source_type", "source_id") where "source_id" is not null;
alter table "better_supabase"."warranty_claims" enable row level security;
revoke all on "better_supabase"."warranty_claims" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claims" to authenticated;
grant all on "better_supabase"."warranty_claims" to service_role;
create policy bsb_warranty_claims_read on "better_supabase"."warranty_claims"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- One item a claim asks for: a part (with the serial of the part replaced),
-- labour or another cost, in the claim's currency.
create table "better_supabase"."warranty_claim_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "position" integer not null default 0,
  "kind" text not null constraint bsb_warranty_claim_lines_kind_check check ("kind" in ('part', 'labour', 'other')),
  "description" text not null constraint bsb_warranty_claim_lines_description_check check (char_length("description") >= 1 and char_length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_warranty_claim_lines_quantity_check check ("quantity" > 0),
  "amount" bigint not null constraint bsb_warranty_claim_lines_amount_check check ("amount" >= 0),
  "serial" text constraint bsb_warranty_claim_lines_serial_check check ("serial" is null or char_length("serial") >= 1 and char_length("serial") <= 120),
  -- A labour line names the manufacturer's labour-time code and the minutes it allows.
  "labour_code" text constraint bsb_warranty_claim_lines_labour_code_check check ("labour_code" is null or char_length("labour_code") >= 1 and char_length("labour_code") <= 40),
  "labour_minutes" integer constraint bsb_warranty_claim_lines_labour_minutes_check check ("labour_minutes" is null or "labour_minutes" >= 0),
  constraint bsb_warranty_claim_lines_check check ("kind" = 'labour' or ("labour_code" is null and "labour_minutes" is null)),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_lines_claim_idx" on "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position");
create index "bsb_warranty_claims_lines_serial_idx" on "better_supabase"."warranty_claim_lines" ("tenant_id", "serial") where "serial" is not null;
alter table "better_supabase"."warranty_claim_lines" enable row level security;
revoke all on "better_supabase"."warranty_claim_lines" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_lines" to authenticated;
grant all on "better_supabase"."warranty_claim_lines" to service_role;
create policy bsb_warranty_claims_lines_read on "better_supabase"."warranty_claim_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- What the manufacturer reported back on a submitted claim.
create table "better_supabase"."warranty_claim_feedback" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "status" text not null constraint bsb_warranty_claim_feedback_status_check check ("status" in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid')),
  "message" text constraint bsb_warranty_claim_feedback_message_check check ("message" is null or char_length("message") >= 1 and char_length("message") <= 2000),
  "reference" text constraint bsb_warranty_claim_feedback_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  "recorded_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_feedback_claim_idx" on "better_supabase"."warranty_claim_feedback" ("tenant_id", "claim_id", "created_at");
alter table "better_supabase"."warranty_claim_feedback" enable row level security;
revoke all on "better_supabase"."warranty_claim_feedback" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_feedback" to authenticated;
grant all on "better_supabase"."warranty_claim_feedback" to service_role;
create policy bsb_warranty_claims_feedback_read on "better_supabase"."warranty_claim_feedback"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- An amount the manufacturer paid, credited back onto the record the claim
-- came from, such as the work order that carried the repair.
create table "better_supabase"."warranty_claim_credits" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "claim_id" uuid not null,
  "source_type" text not null constraint bsb_warranty_claim_credits_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text not null,
  "amount" bigint not null constraint bsb_warranty_claim_credits_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_warranty_claim_credits_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "note" text constraint bsb_warranty_claim_credits_note_check check ("note" is null or char_length("note") >= 1 and char_length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "claim_id") references "better_supabase"."warranty_claims" ("tenant_id", "id") on delete cascade
);
create index "bsb_warranty_claims_credits_claim_idx" on "better_supabase"."warranty_claim_credits" ("tenant_id", "claim_id");
create index "bsb_warranty_claims_credits_source_idx" on "better_supabase"."warranty_claim_credits" ("tenant_id", "source_type", "source_id");
alter table "better_supabase"."warranty_claim_credits" enable row level security;
revoke all on "better_supabase"."warranty_claim_credits" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_credits" to authenticated;
grant all on "better_supabase"."warranty_claim_credits" to service_role;
create policy bsb_warranty_claims_credits_read on "better_supabase"."warranty_claim_credits"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- A draft claim for an asset, covered for amount in currency's minor units.
-- supplierId or manufacturer is required. Needs warranty.write.
create or replace function "better_supabase"."create_warranty_claim"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_title text;
  v_asset text;
  v_supplier text;
  v_manufacturer text;
  v_amount text;
  v_currency text;
  v_reference text;
  v_source_type text;
  v_source_id text;
  v_lines jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_warranty_claim.tenant is not null and coalesce(better_supabase.can('tenant', create_warranty_claim.tenant, 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if jsonb_typeof(create_warranty_claim.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  v_title := btrim(create_warranty_claim.input ->> 'title');
  v_asset := nullif(create_warranty_claim.input ->> 'assetId', '');
  v_supplier := nullif(create_warranty_claim.input ->> 'supplierId', '');
  v_manufacturer := nullif(btrim(create_warranty_claim.input ->> 'manufacturer'), '');
  v_amount := create_warranty_claim.input ->> 'amount';
  v_currency := upper(btrim(create_warranty_claim.input ->> 'currency'));
  v_reference := nullif(btrim(create_warranty_claim.input ->> 'reference'), '');
  v_source_type := nullif(create_warranty_claim.input #>> '{source,type}', '');
  v_source_id := nullif(create_warranty_claim.input #>> '{source,id}', '');
  v_lines := create_warranty_claim.input -> 'lines';
  if v_amount is null and v_lines is not null then
    v_amount := '0';
  end if;
  if v_title is null or char_length(v_title) not between 1 and 200 then
    raise exception 'title must be 1 to 200 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_asset is not null and v_asset !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is not null and v_supplier !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'supplierId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is null and v_manufacturer is null then
    raise exception 'a claim names a supplier or a manufacturer' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_amount is null or v_amount !~ '^[0-9]+$' then
    raise exception 'amount is minor units, as digits' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is an ISO 4217 code' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if (v_source_type is null) <> (v_source_id is null) or v_source_type !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'source is { type, id } with a lowercase type' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if char_length(v_reference) > 120 then
    raise exception 'reference is at most 120 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  insert into "better_supabase"."warranty_claims" (
    "tenant_id", "title", "supplier_id", "manufacturer", "asset_id",
    "amount", "currency", "reference", "source_type", "source_id", "created_by"
  ) values (
    create_warranty_claim.tenant, v_title, v_supplier::uuid, v_manufacturer, v_asset::uuid,
    v_amount::bigint, v_currency, v_reference, v_source_type, v_source_id, auth.uid()
  ) returning * into v_row;
  if v_lines is not null then
    if jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(v_lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
    update "better_supabase"."warranty_claims" x set "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0)
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) to authenticated, service_role;

-- draft -> submitted. Needs warranty.write.
create or replace function "better_supabase"."submit_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = submit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  update "better_supabase"."warranty_claims" x set "status" = 'submitted', "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."submit_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."submit_warranty_claim"(uuid) to authenticated, service_role;

-- submitted -> approved or denied, then either -> closed.
-- Approving or denying stores the decision. Needs warranty.decide.
-- The state machine allows the same edges when it is installed.
create or replace function "better_supabase"."decide_warranty_claim"(claim_id uuid, next_status text, decision text, approved_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_decision text := nullif(btrim(decide_warranty_claim.decision), '');
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = decide_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if not (
    (v_row."status" = 'submitted' and decide_warranty_claim.next_status in ('approved', 'denied'))
    or (v_row."status" in ('approved', 'denied') and decide_warranty_claim.next_status = 'closed')
  ) then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if decide_warranty_claim.next_status in ('approved', 'denied') and v_decision is null then
    raise exception 'a decision says why the claim was approved or denied' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if decide_warranty_claim.approved_amount is not null and (
    decide_warranty_claim.next_status <> 'approved'
    or decide_warranty_claim.approved_amount not between 0 and v_row."amount"
  ) then
    raise exception 'an approved amount comes with approved and is at most the claimed amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "status" = decide_warranty_claim.next_status,
    "decision" = case when decide_warranty_claim.next_status in ('approved', 'denied') then v_decision else x."decision" end,
    "decided_at" = case when decide_warranty_claim.next_status in ('approved', 'denied') then now() else x."decided_at" end,
    "decided_by" = case when decide_warranty_claim.next_status in ('approved', 'denied') then auth.uid() else x."decided_by" end,
    "approved_amount" = case decide_warranty_claim.next_status
      when 'approved' then coalesce(decide_warranty_claim.approved_amount, x."amount")
      when 'denied' then 0
      else x."approved_amount"
    end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'closed' then
    null;
  else
    null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) from public, anon;
grant execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) to authenticated, service_role;

-- Replaces a draft claim's lines; amount becomes their total. Needs
-- warranty.write.
create or replace function "better_supabase"."set_warranty_claim_lines"(claim_id uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = set_warranty_claim_lines.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if jsonb_typeof(set_warranty_claim_lines.lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(set_warranty_claim_lines.lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  update "better_supabase"."warranty_claims" x set
    "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) to authenticated, service_role;

-- Books an amount the supplier paid or credited on an approved claim. The
-- total received can't pass the approved amount. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_claim_receipt"(claim_id uuid, amount bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_claim_receipt.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" not in ('approved', 'closed') or v_row."approved_amount" is null then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_claim_receipt.amount is null or record_warranty_claim_receipt.amount <= 0
      or v_row."received_amount" + record_warranty_claim_receipt.amount > v_row."approved_amount" then
    raise exception 'a receipt is above 0 and the total stays within the approved amount' using errcode = '22023', hint = 'WARRANTY_RECEIPT_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "received_amount" = x."received_amount" + record_warranty_claim_receipt.amount,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) from public, anon;
grant execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) to authenticated, service_role;


-- Files what the manufacturer reported back on a submitted claim: status is
-- one of received, in_review, more_information, accepted, rejected, paid. A reference, such as
-- the manufacturer's claim number, replaces the claim's. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_feedback"(claim_id uuid, status text, message text default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_message text := nullif(btrim(record_warranty_feedback.message), '');
  v_reference text := nullif(btrim(record_warranty_feedback.reference), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_feedback.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_feedback.status is null or record_warranty_feedback.status not in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid') then
    raise exception 'feedback status is one of received, in_review, more_information, accepted, rejected, paid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_feedback" ("tenant_id", "claim_id", "status", "message", "reference", "recorded_by", "created_at")
    values (v_row."tenant_id", v_row."id", record_warranty_feedback.status, v_message, v_reference, auth.uid(), clock_timestamp());
    update "better_supabase"."warranty_claims" x set "reference" = coalesce(v_reference, x."reference"), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  exception when check_violation then
    raise exception 'a message is 1 to 2000 characters and a reference 1 to 120' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) to authenticated, service_role;

-- Books an amount back onto the record the claim came from, such as its work
-- order. The claim needs a source, and the credits can't pass what the
-- manufacturer paid. Needs warranty.decide.
create or replace function "better_supabase"."credit_warranty_claim"(claim_id uuid, amount bigint, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_note text := nullif(btrim(credit_warranty_claim.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = credit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."source_id" is null then
    raise exception 'a credit goes back onto the record the claim came from; the claim has no source' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if credit_warranty_claim.amount is null or credit_warranty_claim.amount <= 0
      or coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0) + credit_warranty_claim.amount > v_row."received_amount" then
    raise exception 'a credit is above 0 and the credits stay within what the manufacturer paid' using errcode = '22023', hint = 'WARRANTY_CREDIT_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_credits" ("tenant_id", "claim_id", "source_type", "source_id", "amount", "currency", "note", "created_by")
    values (v_row."tenant_id", v_row."id", v_row."source_type", v_row."source_id", credit_warranty_claim.amount, v_row."currency", v_note, auth.uid());
  exception when check_violation then
    raise exception 'a note is 1 to 500 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) from public, anon;
grant execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) to authenticated, service_role;

-- The credits booked back onto one record, such as a work order, oldest
-- first. Needs warranty.read.
create or replace function "better_supabase"."list_warranty_credits"(tenant uuid, source_type text, source_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_credits.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_credits.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', k."id", 'claimId', k."claim_id", 'sourceType', k."source_type", 'sourceId', k."source_id", 'amount', k."amount"::text, 'currency', k."currency", 'note', k."note", 'createdAt', k."created_at") order by k."created_at", k."id")
    from "better_supabase"."warranty_claim_credits" k
    where k."tenant_id" = list_warranty_credits.tenant and k."source_type" = list_warranty_credits.source_type and k."source_id" = list_warranty_credits.source_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) to authenticated, service_role;


-- A claim by id. Needs warranty.read.
create or replace function "better_supabase"."get_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = get_warranty_claim.claim_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."get_warranty_claim"(uuid) to authenticated, service_role;

-- Claims of an organization, newest first. filters is { status, assetId (each a
-- value or a list of them), sort, direction, facet, count, limit, after,
-- paged, total, totalCap } (ADR 0749).
-- Needs warranty.read.
create or replace function "better_supabase"."list_warranty_claims"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_warranty_claims.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_claims.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_claims.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'status') = 'array' then v_filters -> 'status' else jsonb_build_array(v_filters -> 'status') end) s
    where s not in ('draft', 'submitted', 'approved', 'denied', 'closed')
  ) then
    raise exception 'status is not a warranty status' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'assetId') = 'array' then v_filters -> 'assetId' else jsonb_build_array(v_filters -> 'assetId') end) s
    where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  ) then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'WARRANTY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
      select 1 from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'amount') then
    raise exception 'sort is one of createdAt, amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."amount", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."amount" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (
          x."amount" <= (v_after ->> 0)::bigint
          and (
            (x."amount" < (v_after ->> 0)::bigint)
            or (x."amount" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."amount" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) to authenticated, service_role;


-- B12: warranty claim lines approved amount, coverage decision link, invoice_warranty_claim
alter table "better_supabase"."warranty_claim_lines"
  add column approved_amount numeric,
  add column coverage_decision_id uuid,
  add column source_type text,
  add column source_id uuid;

alter table "better_supabase"."warranty_claims"
  add column supplier_invoice_id uuid;

create or replace function "better_supabase"."invoice_warranty_claim"(
  claim uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row "better_supabase"."warranty_claims"%rowtype;
  _approved numeric;
begin
  select * into _row from "better_supabase"."warranty_claims" where id = claim;
  if not found then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.read'), false)) then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.write'), false)) then
    raise exception 'not allowed to invoice warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  select coalesce(sum(coalesce(approved_amount, amount, 0)), 0) into _approved
  from "better_supabase"."warranty_claim_lines"
  where claim_id = claim;
  return jsonb_build_object(
    'claimId', claim,
    'approvedAmount', _approved,
    'supplierInvoiceId', _row.supplier_invoice_id
  );
end;
$$;
create trigger bsb_transition_warranty_claim before insert or update of "status" on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_transition_warranty_claim();
create trigger bsb_insert_status_warranty_claim before insert on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_insert_status_warranty_claim();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claims" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claims" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claims" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claims" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_feedback" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_feedback" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_credits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_credits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_credits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_credits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."warranty_claims"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.warranty.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_warranty_claim"(tenant uuid, input jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_warranty_claim"($1, $2) $$;
revoke execute on function "api"."create_warranty_claim"(uuid, jsonb) from public, anon;
grant execute on function "api"."create_warranty_claim"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."submit_warranty_claim"(claim_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."submit_warranty_claim"($1) $$;
revoke execute on function "api"."submit_warranty_claim"(uuid) from public, anon;
grant execute on function "api"."submit_warranty_claim"(uuid) to authenticated, service_role;

create or replace function "api"."decide_warranty_claim"(claim_id uuid, next_status text, decision text, approved_amount bigint default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."decide_warranty_claim"($1, $2, $3, $4) $$;
revoke execute on function "api"."decide_warranty_claim"(uuid, text, text, bigint) from public, anon;
grant execute on function "api"."decide_warranty_claim"(uuid, text, text, bigint) to authenticated, service_role;

create or replace function "api"."set_warranty_claim_lines"(claim_id uuid, lines jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_warranty_claim_lines"($1, $2) $$;
revoke execute on function "api"."set_warranty_claim_lines"(uuid, jsonb) from public, anon;
grant execute on function "api"."set_warranty_claim_lines"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."record_warranty_claim_receipt"(claim_id uuid, amount bigint)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_warranty_claim_receipt"($1, $2) $$;
revoke execute on function "api"."record_warranty_claim_receipt"(uuid, bigint) from public, anon;
grant execute on function "api"."record_warranty_claim_receipt"(uuid, bigint) to authenticated, service_role;

create or replace function "api"."record_warranty_feedback"(claim_id uuid, status text, message text default null, reference text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_warranty_feedback"($1, $2, $3, $4) $$;
revoke execute on function "api"."record_warranty_feedback"(uuid, text, text, text) from public, anon;
grant execute on function "api"."record_warranty_feedback"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."credit_warranty_claim"(claim_id uuid, amount bigint, note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."credit_warranty_claim"($1, $2, $3) $$;
revoke execute on function "api"."credit_warranty_claim"(uuid, bigint, text) from public, anon;
grant execute on function "api"."credit_warranty_claim"(uuid, bigint, text) to authenticated, service_role;

create or replace function "api"."list_warranty_credits"(tenant uuid, source_type text, source_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_warranty_credits"($1, $2, $3) $$;
revoke execute on function "api"."list_warranty_credits"(uuid, text, text) from public, anon;
grant execute on function "api"."list_warranty_credits"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."get_warranty_claim"(claim_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_warranty_claim"($1) $$;
revoke execute on function "api"."get_warranty_claim"(uuid) from public, anon;
grant execute on function "api"."get_warranty_claim"(uuid) to authenticated, service_role;

create or replace function "api"."list_warranty_claims"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_warranty_claims"($1, $2) $$;
revoke execute on function "api"."list_warranty_claims"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_warranty_claims"(uuid, jsonb) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block-data warranty
-- @bsb-hash sha256:f11159a06fcec26c962185d484ef4eeef74da44d79c26701a0fff694ecbc7990
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('warranty', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block warranty@2 managed
-- @bsb-hash sha256:89dc817aa5a6d218efc8726a63e9d994d3fb2b272123f764572102c741974a1f
-- Warranty claims, for an asset or for a part or purchase without one: the supplier or manufacturer, part and labour lines with serials, the covered and approved amounts, receipts, a status, a decision and attachments on the claim.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Warranty claims: a supplier or manufacturer, an optional asset, a covered amount and
-- a decision. Status moves draft, submitted, approved or denied, then closed.

-- better_supabase.warranty_claims is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."warranty_claims" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."warranty_claims" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."warranty_claims" add column if not exists "title" text constraint bsb_warranty_claims_title_check check (char_length("title") >= 1 and char_length("title") <= 200);
alter table "better_supabase"."warranty_claims" add column if not exists "supplier_id" uuid;
alter table "better_supabase"."warranty_claims" add column if not exists "manufacturer" text;
alter table "better_supabase"."warranty_claims" add column if not exists "asset_id" uuid;
alter table "better_supabase"."warranty_claims" add column if not exists "amount" bigint constraint bsb_warranty_claims_amount_check check ("amount" >= 0);
alter table "better_supabase"."warranty_claims" add column if not exists "currency" text constraint bsb_warranty_claims_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."warranty_claims" add column if not exists "status" text not null default 'draft' constraint bsb_warranty_claims_status_check check ("status" in ('draft', 'submitted', 'approved', 'denied', 'closed'));
alter table "better_supabase"."warranty_claims" add column if not exists "decision" text;
alter table "better_supabase"."warranty_claims" add column if not exists "decided_at" timestamptz;
alter table "better_supabase"."warranty_claims" add column if not exists "decided_by" uuid;
alter table "better_supabase"."warranty_claims" add column if not exists "reference" text constraint bsb_warranty_claims_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120);
alter table "better_supabase"."warranty_claims" add column if not exists "source_type" text constraint bsb_warranty_claims_source_type_check check ("source_type" is null or "source_type" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."warranty_claims" add column if not exists "source_id" text;
alter table "better_supabase"."warranty_claims" add column if not exists "approved_amount" bigint constraint bsb_warranty_claims_check check ("approved_amount" is null or "approved_amount" >= 0 and "approved_amount" <= "amount");
alter table "better_supabase"."warranty_claims" add column if not exists "received_amount" bigint not null default 0 constraint bsb_warranty_claims_received_amount_check check ("received_amount" >= 0);
alter table "better_supabase"."warranty_claims" add column if not exists "created_by" uuid;
alter table "better_supabase"."warranty_claims" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."warranty_claims" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "warranty_claims_id_idx" on "better_supabase"."warranty_claims" ("id");
create index if not exists "bsb_warranty_claims_asset_idx" on "better_supabase"."warranty_claims" ("tenant_id", "asset_id") where "asset_id" is not null;
create index if not exists "bsb_warranty_claims_status_idx" on "better_supabase"."warranty_claims" ("tenant_id", "status");
create index if not exists "bsb_warranty_claims_source_idx" on "better_supabase"."warranty_claims" ("tenant_id", "source_type", "source_id") where "source_id" is not null;
alter table "better_supabase"."warranty_claims" enable row level security;
grant select on "better_supabase"."warranty_claims" to authenticated;
grant all on "better_supabase"."warranty_claims" to service_role;
create policy bsb_warranty_claims_read on "better_supabase"."warranty_claims"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- One item a claim asks for: a part (with the serial of the part replaced),
-- labour or another cost, in the claim's currency.
-- better_supabase.warranty_claim_lines is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."warranty_claim_lines" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."warranty_claim_lines" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."warranty_claim_lines" add column if not exists "claim_id" uuid;
alter table "better_supabase"."warranty_claim_lines" add column if not exists "position" integer not null default 0;
alter table "better_supabase"."warranty_claim_lines" add column if not exists "kind" text constraint bsb_warranty_claim_lines_kind_check check ("kind" in ('part', 'labour', 'other'));
alter table "better_supabase"."warranty_claim_lines" add column if not exists "description" text constraint bsb_warranty_claim_lines_description_check check (char_length("description") >= 1 and char_length("description") <= 500);
alter table "better_supabase"."warranty_claim_lines" add column if not exists "quantity" numeric not null default 1 constraint bsb_warranty_claim_lines_quantity_check check ("quantity" > 0);
alter table "better_supabase"."warranty_claim_lines" add column if not exists "amount" bigint constraint bsb_warranty_claim_lines_amount_check check ("amount" >= 0);
alter table "better_supabase"."warranty_claim_lines" add column if not exists "serial" text constraint bsb_warranty_claim_lines_serial_check check ("serial" is null or char_length("serial") >= 1 and char_length("serial") <= 120);
alter table "better_supabase"."warranty_claim_lines" add column if not exists "labour_code" text constraint bsb_warranty_claim_lines_labour_code_check check ("labour_code" is null or char_length("labour_code") >= 1 and char_length("labour_code") <= 40);
alter table "better_supabase"."warranty_claim_lines" add column if not exists "labour_minutes" integer constraint bsb_warranty_claim_lines_labour_minutes_check check ("labour_minutes" is null or "labour_minutes" >= 0);
create index if not exists "warranty_claim_lines_id_idx" on "better_supabase"."warranty_claim_lines" ("id");
alter table "better_supabase"."warranty_claim_lines" add column if not exists "labour_code" text constraint bsb_warranty_claim_lines_labour_code_check1 check ("labour_code" is null or char_length("labour_code") >= 1 and char_length("labour_code") <= 40);
alter table "better_supabase"."warranty_claim_lines" add column if not exists "labour_minutes" integer constraint bsb_warranty_claim_lines_labour_minutes_check1 check ("labour_minutes" is null or "labour_minutes" >= 0);
create index if not exists "bsb_warranty_claims_lines_claim_idx" on "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position");
create index if not exists "bsb_warranty_claims_lines_serial_idx" on "better_supabase"."warranty_claim_lines" ("tenant_id", "serial") where "serial" is not null;
alter table "better_supabase"."warranty_claim_lines" enable row level security;
grant select on "better_supabase"."warranty_claim_lines" to authenticated;
grant all on "better_supabase"."warranty_claim_lines" to service_role;
create policy bsb_warranty_claims_lines_read on "better_supabase"."warranty_claim_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- What the manufacturer reported back on a submitted claim.
-- better_supabase.warranty_claim_feedback is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."warranty_claim_feedback" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."warranty_claim_feedback" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."warranty_claim_feedback" add column if not exists "claim_id" uuid;
alter table "better_supabase"."warranty_claim_feedback" add column if not exists "status" text constraint bsb_warranty_claim_feedback_status_check check ("status" in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid'));
alter table "better_supabase"."warranty_claim_feedback" add column if not exists "message" text constraint bsb_warranty_claim_feedback_message_check check ("message" is null or char_length("message") >= 1 and char_length("message") <= 2000);
alter table "better_supabase"."warranty_claim_feedback" add column if not exists "reference" text constraint bsb_warranty_claim_feedback_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120);
alter table "better_supabase"."warranty_claim_feedback" add column if not exists "recorded_by" uuid;
alter table "better_supabase"."warranty_claim_feedback" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "warranty_claim_feedback_id_idx" on "better_supabase"."warranty_claim_feedback" ("id");
create index if not exists "bsb_warranty_claims_feedback_claim_idx" on "better_supabase"."warranty_claim_feedback" ("tenant_id", "claim_id", "created_at");
alter table "better_supabase"."warranty_claim_feedback" enable row level security;
grant select on "better_supabase"."warranty_claim_feedback" to authenticated;
grant all on "better_supabase"."warranty_claim_feedback" to service_role;
create policy bsb_warranty_claims_feedback_read on "better_supabase"."warranty_claim_feedback"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- An amount the manufacturer paid, credited back onto the record the claim
-- came from, such as the work order that carried the repair.
-- better_supabase.warranty_claim_credits is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."warranty_claim_credits" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."warranty_claim_credits" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."warranty_claim_credits" add column if not exists "claim_id" uuid;
alter table "better_supabase"."warranty_claim_credits" add column if not exists "source_type" text constraint bsb_warranty_claim_credits_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."warranty_claim_credits" add column if not exists "source_id" text;
alter table "better_supabase"."warranty_claim_credits" add column if not exists "amount" bigint constraint bsb_warranty_claim_credits_amount_check check ("amount" > 0);
alter table "better_supabase"."warranty_claim_credits" add column if not exists "currency" text constraint bsb_warranty_claim_credits_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."warranty_claim_credits" add column if not exists "note" text constraint bsb_warranty_claim_credits_note_check check ("note" is null or char_length("note") >= 1 and char_length("note") <= 500);
alter table "better_supabase"."warranty_claim_credits" add column if not exists "created_by" uuid;
alter table "better_supabase"."warranty_claim_credits" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "warranty_claim_credits_id_idx" on "better_supabase"."warranty_claim_credits" ("id");
create index if not exists "bsb_warranty_claims_credits_claim_idx" on "better_supabase"."warranty_claim_credits" ("tenant_id", "claim_id");
create index if not exists "bsb_warranty_claims_credits_source_idx" on "better_supabase"."warranty_claim_credits" ("tenant_id", "source_type", "source_id");
alter table "better_supabase"."warranty_claim_credits" enable row level security;
grant select on "better_supabase"."warranty_claim_credits" to authenticated;
grant all on "better_supabase"."warranty_claim_credits" to service_role;
create policy bsb_warranty_claims_credits_read on "better_supabase"."warranty_claim_credits"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- A draft claim for an asset, covered for amount in currency's minor units.
-- supplierId or manufacturer is required. Needs warranty.write.
create or replace function "better_supabase"."create_warranty_claim"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_title text;
  v_asset text;
  v_supplier text;
  v_manufacturer text;
  v_amount text;
  v_currency text;
  v_reference text;
  v_source_type text;
  v_source_id text;
  v_lines jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_warranty_claim.tenant is not null and coalesce(better_supabase.can('tenant', create_warranty_claim.tenant, 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if jsonb_typeof(create_warranty_claim.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  v_title := btrim(create_warranty_claim.input ->> 'title');
  v_asset := nullif(create_warranty_claim.input ->> 'assetId', '');
  v_supplier := nullif(create_warranty_claim.input ->> 'supplierId', '');
  v_manufacturer := nullif(btrim(create_warranty_claim.input ->> 'manufacturer'), '');
  v_amount := create_warranty_claim.input ->> 'amount';
  v_currency := upper(btrim(create_warranty_claim.input ->> 'currency'));
  v_reference := nullif(btrim(create_warranty_claim.input ->> 'reference'), '');
  v_source_type := nullif(create_warranty_claim.input #>> '{source,type}', '');
  v_source_id := nullif(create_warranty_claim.input #>> '{source,id}', '');
  v_lines := create_warranty_claim.input -> 'lines';
  if v_amount is null and v_lines is not null then
    v_amount := '0';
  end if;
  if v_title is null or char_length(v_title) not between 1 and 200 then
    raise exception 'title must be 1 to 200 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_asset is not null and v_asset !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is not null and v_supplier !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'supplierId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is null and v_manufacturer is null then
    raise exception 'a claim names a supplier or a manufacturer' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_amount is null or v_amount !~ '^[0-9]+$' then
    raise exception 'amount is minor units, as digits' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is an ISO 4217 code' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if (v_source_type is null) <> (v_source_id is null) or v_source_type !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'source is { type, id } with a lowercase type' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if char_length(v_reference) > 120 then
    raise exception 'reference is at most 120 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  insert into "better_supabase"."warranty_claims" (
    "tenant_id", "title", "supplier_id", "manufacturer", "asset_id",
    "amount", "currency", "reference", "source_type", "source_id", "created_by"
  ) values (
    create_warranty_claim.tenant, v_title, v_supplier::uuid, v_manufacturer, v_asset::uuid,
    v_amount::bigint, v_currency, v_reference, v_source_type, v_source_id, auth.uid()
  ) returning * into v_row;
  if v_lines is not null then
    if jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(v_lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
    update "better_supabase"."warranty_claims" x set "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0)
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) to authenticated, service_role;

-- draft -> submitted. Needs warranty.write.
create or replace function "better_supabase"."submit_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = submit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  update "better_supabase"."warranty_claims" x set "status" = 'submitted', "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."submit_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."submit_warranty_claim"(uuid) to authenticated, service_role;

-- submitted -> approved or denied, then either -> closed.
-- Approving or denying stores the decision. Needs warranty.decide.
-- The state machine allows the same edges when it is installed.
create or replace function "better_supabase"."decide_warranty_claim"(claim_id uuid, next_status text, decision text, approved_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_decision text := nullif(btrim(decide_warranty_claim.decision), '');
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = decide_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if not (
    (v_row."status" = 'submitted' and decide_warranty_claim.next_status in ('approved', 'denied'))
    or (v_row."status" in ('approved', 'denied') and decide_warranty_claim.next_status = 'closed')
  ) then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if decide_warranty_claim.next_status in ('approved', 'denied') and v_decision is null then
    raise exception 'a decision says why the claim was approved or denied' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if decide_warranty_claim.approved_amount is not null and (
    decide_warranty_claim.next_status <> 'approved'
    or decide_warranty_claim.approved_amount not between 0 and v_row."amount"
  ) then
    raise exception 'an approved amount comes with approved and is at most the claimed amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "status" = decide_warranty_claim.next_status,
    "decision" = case when decide_warranty_claim.next_status in ('approved', 'denied') then v_decision else x."decision" end,
    "decided_at" = case when decide_warranty_claim.next_status in ('approved', 'denied') then now() else x."decided_at" end,
    "decided_by" = case when decide_warranty_claim.next_status in ('approved', 'denied') then auth.uid() else x."decided_by" end,
    "approved_amount" = case decide_warranty_claim.next_status
      when 'approved' then coalesce(decide_warranty_claim.approved_amount, x."amount")
      when 'denied' then 0
      else x."approved_amount"
    end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'closed' then
    null;
  else
    null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) from public, anon;
grant execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) to authenticated, service_role;

-- Replaces a draft claim's lines; amount becomes their total. Needs
-- warranty.write.
create or replace function "better_supabase"."set_warranty_claim_lines"(claim_id uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = set_warranty_claim_lines.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if jsonb_typeof(set_warranty_claim_lines.lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("tenant_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."tenant_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(set_warranty_claim_lines.lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  update "better_supabase"."warranty_claims" x set
    "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) to authenticated, service_role;

-- Books an amount the supplier paid or credited on an approved claim. The
-- total received can't pass the approved amount. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_claim_receipt"(claim_id uuid, amount bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_claim_receipt.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" not in ('approved', 'closed') or v_row."approved_amount" is null then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_claim_receipt.amount is null or record_warranty_claim_receipt.amount <= 0
      or v_row."received_amount" + record_warranty_claim_receipt.amount > v_row."approved_amount" then
    raise exception 'a receipt is above 0 and the total stays within the approved amount' using errcode = '22023', hint = 'WARRANTY_RECEIPT_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "received_amount" = x."received_amount" + record_warranty_claim_receipt.amount,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) from public, anon;
grant execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) to authenticated, service_role;


-- Files what the manufacturer reported back on a submitted claim: status is
-- one of received, in_review, more_information, accepted, rejected, paid. A reference, such as
-- the manufacturer's claim number, replaces the claim's. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_feedback"(claim_id uuid, status text, message text default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_message text := nullif(btrim(record_warranty_feedback.message), '');
  v_reference text := nullif(btrim(record_warranty_feedback.reference), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_feedback.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_feedback.status is null or record_warranty_feedback.status not in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid') then
    raise exception 'feedback status is one of received, in_review, more_information, accepted, rejected, paid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_feedback" ("tenant_id", "claim_id", "status", "message", "reference", "recorded_by", "created_at")
    values (v_row."tenant_id", v_row."id", record_warranty_feedback.status, v_message, v_reference, auth.uid(), clock_timestamp());
    update "better_supabase"."warranty_claims" x set "reference" = coalesce(v_reference, x."reference"), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  exception when check_violation then
    raise exception 'a message is 1 to 2000 characters and a reference 1 to 120' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) to authenticated, service_role;

-- Books an amount back onto the record the claim came from, such as its work
-- order. The claim needs a source, and the credits can't pass what the
-- manufacturer paid. Needs warranty.decide.
create or replace function "better_supabase"."credit_warranty_claim"(claim_id uuid, amount bigint, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_note text := nullif(btrim(credit_warranty_claim.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = credit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."source_id" is null then
    raise exception 'a credit goes back onto the record the claim came from; the claim has no source' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if credit_warranty_claim.amount is null or credit_warranty_claim.amount <= 0
      or coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0) + credit_warranty_claim.amount > v_row."received_amount" then
    raise exception 'a credit is above 0 and the credits stay within what the manufacturer paid' using errcode = '22023', hint = 'WARRANTY_CREDIT_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_credits" ("tenant_id", "claim_id", "source_type", "source_id", "amount", "currency", "note", "created_by")
    values (v_row."tenant_id", v_row."id", v_row."source_type", v_row."source_id", credit_warranty_claim.amount, v_row."currency", v_note, auth.uid());
  exception when check_violation then
    raise exception 'a note is 1 to 500 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) from public, anon;
grant execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) to authenticated, service_role;

-- The credits booked back onto one record, such as a work order, oldest
-- first. Needs warranty.read.
create or replace function "better_supabase"."list_warranty_credits"(tenant uuid, source_type text, source_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_credits.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_credits.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', k."id", 'claimId', k."claim_id", 'sourceType', k."source_type", 'sourceId', k."source_id", 'amount', k."amount"::text, 'currency', k."currency", 'note', k."note", 'createdAt', k."created_at") order by k."created_at", k."id")
    from "better_supabase"."warranty_claim_credits" k
    where k."tenant_id" = list_warranty_credits.tenant and k."source_type" = list_warranty_credits.source_type and k."source_id" = list_warranty_credits.source_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) to authenticated, service_role;


-- A claim by id. Needs warranty.read.
create or replace function "better_supabase"."get_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = get_warranty_claim.claim_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."tenant_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."get_warranty_claim"(uuid) to authenticated, service_role;

-- Claims of an organization, newest first. filters is { status, assetId (each a
-- value or a list of them), sort, direction, facet, count, limit, after,
-- paged, total, totalCap } (ADR 0749).
-- Needs warranty.read.
create or replace function "better_supabase"."list_warranty_claims"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_warranty_claims.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_claims.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_claims.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'status') = 'array' then v_filters -> 'status' else jsonb_build_array(v_filters -> 'status') end) s
    where s not in ('draft', 'submitted', 'approved', 'denied', 'closed')
  ) then
    raise exception 'status is not a warranty status' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'assetId') = 'array' then v_filters -> 'assetId' else jsonb_build_array(v_filters -> 'assetId') end) s
    where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  ) then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'WARRANTY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
      select 1 from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'amount') then
    raise exception 'sort is one of createdAt, amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."amount", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."amount" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (
          x."amount" <= (v_after ->> 0)::bigint
          and (
            (x."amount" < (v_after ->> 0)::bigint)
            or (x."amount" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."amount" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."warranty_claims" x
      where x."tenant_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) to authenticated, service_role;


-- B12: warranty claim lines approved amount, coverage decision link, invoice_warranty_claim
alter table "better_supabase"."warranty_claim_lines"
  add column if not exists approved_amount numeric,
  add column if not exists coverage_decision_id uuid,
  add column if not exists source_type text,
  add column if not exists source_id uuid;

alter table "better_supabase"."warranty_claims"
  add column if not exists supplier_invoice_id uuid;

create or replace function "better_supabase"."invoice_warranty_claim"(
  claim uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row "better_supabase"."warranty_claims"%rowtype;
  _approved numeric;
begin
  select * into _row from "better_supabase"."warranty_claims" where id = claim;
  if not found then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.read'), false)) then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'warranty.write'), false)) then
    raise exception 'not allowed to invoice warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  select coalesce(sum(coalesce(approved_amount, amount, 0)), 0) into _approved
  from "better_supabase"."warranty_claim_lines"
  where claim_id = claim;
  return jsonb_build_object(
    'claimId', claim,
    'approvedAmount', _approved,
    'supplierInvoiceId', _row.supplier_invoice_id
  );
end;
$$;
create trigger bsb_transition_warranty_claim before insert or update of "status" on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_transition_warranty_claim();
create trigger bsb_insert_status_warranty_claim before insert on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_insert_status_warranty_claim();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claims" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claims" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claims" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claims" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_feedback" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_feedback" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_credits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_credits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_credits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_credits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."warranty_claims"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block-data warranty
-- @bsb-hash sha256:f11159a06fcec26c962185d484ef4eeef74da44d79c26701a0fff694ecbc7990
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('warranty', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block warranty@2 managed
-- @bsb-hash sha256:de61ef476a7fb8e6ef0353ca1aca7229c6f008283e53e2ece8841d94e4254367
-- Warranty claims, for an asset or for a part or purchase without one: the supplier or manufacturer, part and labour lines with serials, the covered and approved amounts, receipts, a status, a decision and attachments on the claim.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Warranty claims: a supplier or manufacturer, an optional asset, a covered amount and
-- a decision. Status moves draft, submitted, approved or denied, then closed.

create table "better_supabase"."warranty_claims" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "title" text not null constraint bsb_warranty_claims_title_check check (char_length("title") >= 1 and char_length("title") <= 200),
  "supplier_id" uuid,
  "manufacturer" text,
  "asset_id" uuid,
  "amount" bigint not null constraint bsb_warranty_claims_amount_check check ("amount" >= 0),
  "currency" text not null constraint bsb_warranty_claims_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "status" text not null default 'draft' constraint bsb_warranty_claims_status_check check ("status" in ('draft', 'submitted', 'approved', 'denied', 'closed')),
  "decision" text,
  "decided_at" timestamptz,
  "decided_by" uuid,
  -- The supplier's return or RMA number.
  "reference" text constraint bsb_warranty_claims_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  -- The record the claim came from, such as the work order that replaced the part.
  "source_type" text constraint bsb_warranty_claims_source_type_check check ("source_type" is null or "source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text,
  -- What the supplier agreed to pay, at most amount, and what it paid so far.
  "approved_amount" bigint constraint bsb_warranty_claims_check check ("approved_amount" is null or "approved_amount" >= 0 and "approved_amount" <= "amount"),
  "received_amount" bigint not null default 0 constraint bsb_warranty_claims_received_amount_check check ("received_amount" >= 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  -- A claim names the supplier, the manufacturer, or both.
  constraint bsb_warranty_claims_check1 check ("supplier_id" is not null or nullif(btrim("manufacturer"), '') is not null),
  constraint bsb_warranty_claims_check2 check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_warranty_claims_check3 check ("received_amount" <= coalesce("approved_amount", 0)),
  unique ("org_id", "id")
);
create index "bsb_warranty_claims_asset_idx" on "better_supabase"."warranty_claims" ("org_id", "asset_id") where "asset_id" is not null;
create index "bsb_warranty_claims_status_idx" on "better_supabase"."warranty_claims" ("org_id", "status");
create index "bsb_warranty_claims_source_idx" on "better_supabase"."warranty_claims" ("org_id", "source_type", "source_id") where "source_id" is not null;
alter table "better_supabase"."warranty_claims" enable row level security;
revoke all on "better_supabase"."warranty_claims" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claims" to authenticated;
grant all on "better_supabase"."warranty_claims" to service_role;
create policy bsb_warranty_claims_read on "better_supabase"."warranty_claims"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- One item a claim asks for: a part (with the serial of the part replaced),
-- labour or another cost, in the claim's currency.
create table "better_supabase"."warranty_claim_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "claim_id" uuid not null,
  "position" integer not null default 0,
  "kind" text not null constraint bsb_warranty_claim_lines_kind_check check ("kind" in ('part', 'labour', 'other')),
  "description" text not null constraint bsb_warranty_claim_lines_description_check check (char_length("description") >= 1 and char_length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_warranty_claim_lines_quantity_check check ("quantity" > 0),
  "amount" bigint not null constraint bsb_warranty_claim_lines_amount_check check ("amount" >= 0),
  "serial" text constraint bsb_warranty_claim_lines_serial_check check ("serial" is null or char_length("serial") >= 1 and char_length("serial") <= 120),
  -- A labour line names the manufacturer's labour-time code and the minutes it allows.
  "labour_code" text constraint bsb_warranty_claim_lines_labour_code_check check ("labour_code" is null or char_length("labour_code") >= 1 and char_length("labour_code") <= 40),
  "labour_minutes" integer constraint bsb_warranty_claim_lines_labour_minutes_check check ("labour_minutes" is null or "labour_minutes" >= 0),
  constraint bsb_warranty_claim_lines_check check ("kind" = 'labour' or ("labour_code" is null and "labour_minutes" is null)),
  foreign key ("org_id", "claim_id") references "better_supabase"."warranty_claims" ("org_id", "id") on delete cascade
);
create index "bsb_warranty_claims_lines_claim_idx" on "better_supabase"."warranty_claim_lines" ("org_id", "claim_id", "position");
create index "bsb_warranty_claims_lines_serial_idx" on "better_supabase"."warranty_claim_lines" ("org_id", "serial") where "serial" is not null;
alter table "better_supabase"."warranty_claim_lines" enable row level security;
revoke all on "better_supabase"."warranty_claim_lines" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_lines" to authenticated;
grant all on "better_supabase"."warranty_claim_lines" to service_role;
create policy bsb_warranty_claims_lines_read on "better_supabase"."warranty_claim_lines"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- What the manufacturer reported back on a submitted claim.
create table "better_supabase"."warranty_claim_feedback" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "claim_id" uuid not null,
  "status" text not null constraint bsb_warranty_claim_feedback_status_check check ("status" in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid')),
  "message" text constraint bsb_warranty_claim_feedback_message_check check ("message" is null or char_length("message") >= 1 and char_length("message") <= 2000),
  "reference" text constraint bsb_warranty_claim_feedback_reference_check check ("reference" is null or char_length("reference") >= 1 and char_length("reference") <= 120),
  "recorded_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("org_id", "claim_id") references "better_supabase"."warranty_claims" ("org_id", "id") on delete cascade
);
create index "bsb_warranty_claims_feedback_claim_idx" on "better_supabase"."warranty_claim_feedback" ("org_id", "claim_id", "created_at");
alter table "better_supabase"."warranty_claim_feedback" enable row level security;
revoke all on "better_supabase"."warranty_claim_feedback" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_feedback" to authenticated;
grant all on "better_supabase"."warranty_claim_feedback" to service_role;
create policy bsb_warranty_claims_feedback_read on "better_supabase"."warranty_claim_feedback"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- An amount the manufacturer paid, credited back onto the record the claim
-- came from, such as the work order that carried the repair.
create table "better_supabase"."warranty_claim_credits" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "claim_id" uuid not null,
  "source_type" text not null constraint bsb_warranty_claim_credits_source_type_check check ("source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id" text not null,
  "amount" bigint not null constraint bsb_warranty_claim_credits_amount_check check ("amount" > 0),
  "currency" text not null constraint bsb_warranty_claim_credits_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "note" text constraint bsb_warranty_claim_credits_note_check check ("note" is null or char_length("note") >= 1 and char_length("note") <= 500),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("org_id", "claim_id") references "better_supabase"."warranty_claims" ("org_id", "id") on delete cascade
);
create index "bsb_warranty_claims_credits_claim_idx" on "better_supabase"."warranty_claim_credits" ("org_id", "claim_id");
create index "bsb_warranty_claims_credits_source_idx" on "better_supabase"."warranty_claim_credits" ("org_id", "source_type", "source_id");
alter table "better_supabase"."warranty_claim_credits" enable row level security;
revoke all on "better_supabase"."warranty_claim_credits" from public, anon, authenticated;
grant select on "better_supabase"."warranty_claim_credits" to authenticated;
grant all on "better_supabase"."warranty_claim_credits" to service_role;
create policy bsb_warranty_claims_credits_read on "better_supabase"."warranty_claim_credits"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))));

-- A draft claim for an asset, covered for amount in currency's minor units.
-- supplierId or manufacturer is required. Needs warranty.write.
create or replace function "better_supabase"."create_warranty_claim"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_title text;
  v_asset text;
  v_supplier text;
  v_manufacturer text;
  v_amount text;
  v_currency text;
  v_reference text;
  v_source_type text;
  v_source_id text;
  v_lines jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_warranty_claim.tenant is not null and coalesce(better_supabase.can('tenant', create_warranty_claim.tenant, 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if jsonb_typeof(create_warranty_claim.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  v_title := btrim(create_warranty_claim.input ->> 'title');
  v_asset := nullif(create_warranty_claim.input ->> 'assetId', '');
  v_supplier := nullif(create_warranty_claim.input ->> 'supplierId', '');
  v_manufacturer := nullif(btrim(create_warranty_claim.input ->> 'manufacturer'), '');
  v_amount := create_warranty_claim.input ->> 'amount';
  v_currency := upper(btrim(create_warranty_claim.input ->> 'currency'));
  v_reference := nullif(btrim(create_warranty_claim.input ->> 'reference'), '');
  v_source_type := nullif(create_warranty_claim.input #>> '{source,type}', '');
  v_source_id := nullif(create_warranty_claim.input #>> '{source,id}', '');
  v_lines := create_warranty_claim.input -> 'lines';
  if v_amount is null and v_lines is not null then
    v_amount := '0';
  end if;
  if v_title is null or char_length(v_title) not between 1 and 200 then
    raise exception 'title must be 1 to 200 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_asset is not null and v_asset !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is not null and v_supplier !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    raise exception 'supplierId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_supplier is null and v_manufacturer is null then
    raise exception 'a claim names a supplier or a manufacturer' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_amount is null or v_amount !~ '^[0-9]+$' then
    raise exception 'amount is minor units, as digits' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'currency is an ISO 4217 code' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if (v_source_type is null) <> (v_source_id is null) or v_source_type !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'source is { type, id } with a lowercase type' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if char_length(v_reference) > 120 then
    raise exception 'reference is at most 120 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  insert into "better_supabase"."warranty_claims" (
    "org_id", "title", "supplier_id", "manufacturer", "asset_id",
    "amount", "currency", "reference", "source_type", "source_id", "created_by"
  ) values (
    create_warranty_claim.tenant, v_title, v_supplier::uuid, v_manufacturer, v_asset::uuid,
    v_amount::bigint, v_currency, v_reference, v_source_type, v_source_id, auth.uid()
  ) returning * into v_row;
  if v_lines is not null then
    if jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("org_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."org_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(v_lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
    update "better_supabase"."warranty_claims" x set "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0)
    where x."id" = v_row."id"
    returning * into v_row;
  end if;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."org_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_warranty_claim"(uuid, jsonb) to authenticated, service_role;

-- draft -> submitted. Needs warranty.write.
create or replace function "better_supabase"."submit_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = submit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  update "better_supabase"."warranty_claims" x set "status" = 'submitted', "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."org_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."submit_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."submit_warranty_claim"(uuid) to authenticated, service_role;

-- submitted -> approved or denied, then either -> closed.
-- Approving or denying stores the decision. Needs warranty.decide.
-- The state machine allows the same edges when it is installed.
create or replace function "better_supabase"."decide_warranty_claim"(claim_id uuid, next_status text, decision text, approved_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_decision text := nullif(btrim(decide_warranty_claim.decision), '');
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = decide_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if not (
    (v_row."status" = 'submitted' and decide_warranty_claim.next_status in ('approved', 'denied'))
    or (v_row."status" in ('approved', 'denied') and decide_warranty_claim.next_status = 'closed')
  ) then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if decide_warranty_claim.next_status in ('approved', 'denied') and v_decision is null then
    raise exception 'a decision says why the claim was approved or denied' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if decide_warranty_claim.approved_amount is not null and (
    decide_warranty_claim.next_status <> 'approved'
    or decide_warranty_claim.approved_amount not between 0 and v_row."amount"
  ) then
    raise exception 'an approved amount comes with approved and is at most the claimed amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "status" = decide_warranty_claim.next_status,
    "decision" = case when decide_warranty_claim.next_status in ('approved', 'denied') then v_decision else x."decision" end,
    "decided_at" = case when decide_warranty_claim.next_status in ('approved', 'denied') then now() else x."decided_at" end,
    "decided_by" = case when decide_warranty_claim.next_status in ('approved', 'denied') then auth.uid() else x."decided_by" end,
    "approved_amount" = case decide_warranty_claim.next_status
      when 'approved' then coalesce(decide_warranty_claim.approved_amount, x."amount")
      when 'denied' then 0
      else x."approved_amount"
    end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'closed' then
    null;
  else
    null;
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."org_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) from public, anon;
grant execute on function "better_supabase"."decide_warranty_claim"(uuid, text, text, bigint) to authenticated, service_role;

-- Replaces a draft claim's lines; amount becomes their total. Needs
-- warranty.write.
create or replace function "better_supabase"."set_warranty_claim_lines"(claim_id uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = set_warranty_claim_lines.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.write'), false))) then
    raise exception 'not allowed to write warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" is distinct from 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if jsonb_typeof(set_warranty_claim_lines.lines) is distinct from 'array' then
    raise exception 'lines is a list' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  delete from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id";
  begin
    insert into "better_supabase"."warranty_claim_lines" ("org_id", "claim_id", "position", "kind", "description", "quantity", "amount", "serial", "labour_code", "labour_minutes")
    select v_row."org_id", v_row."id", e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(set_warranty_claim_lines.lines) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line has a kind (part, labour, other), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  update "better_supabase"."warranty_claims" x set
    "amount" = coalesce((select sum(l."amount") from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"), 0),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."org_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."set_warranty_claim_lines"(uuid, jsonb) to authenticated, service_role;

-- Books an amount the supplier paid or credited on an approved claim. The
-- total received can't pass the approved amount. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_claim_receipt"(claim_id uuid, amount bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_claim_receipt.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" not in ('approved', 'closed') or v_row."approved_amount" is null then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_claim_receipt.amount is null or record_warranty_claim_receipt.amount <= 0
      or v_row."received_amount" + record_warranty_claim_receipt.amount > v_row."approved_amount" then
    raise exception 'a receipt is above 0 and the total stays within the approved amount' using errcode = '22023', hint = 'WARRANTY_RECEIPT_INVALID';
  end if;
  update "better_supabase"."warranty_claims" x set
    "received_amount" = x."received_amount" + record_warranty_claim_receipt.amount,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."org_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) from public, anon;
grant execute on function "better_supabase"."record_warranty_claim_receipt"(uuid, bigint) to authenticated, service_role;


-- Files what the manufacturer reported back on a submitted claim: status is
-- one of received, in_review, more_information, accepted, rejected, paid. A reference, such as
-- the manufacturer's claim number, replaces the claim's. Needs warranty.decide.
create or replace function "better_supabase"."record_warranty_feedback"(claim_id uuid, status text, message text default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_message text := nullif(btrim(record_warranty_feedback.message), '');
  v_reference text := nullif(btrim(record_warranty_feedback.reference), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = record_warranty_feedback.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'that status change is not allowed' using errcode = '42501', hint = 'WARRANTY_TRANSITION';
  end if;
  if record_warranty_feedback.status is null or record_warranty_feedback.status not in ('received', 'in_review', 'more_information', 'accepted', 'rejected', 'paid') then
    raise exception 'feedback status is one of received, in_review, more_information, accepted, rejected, paid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_feedback" ("org_id", "claim_id", "status", "message", "reference", "recorded_by", "created_at")
    values (v_row."org_id", v_row."id", record_warranty_feedback.status, v_message, v_reference, auth.uid(), clock_timestamp());
    update "better_supabase"."warranty_claims" x set "reference" = coalesce(v_reference, x."reference"), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  exception when check_violation then
    raise exception 'a message is 1 to 2000 characters and a reference 1 to 120' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."org_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."record_warranty_feedback"(uuid, text, text, text) to authenticated, service_role;

-- Books an amount back onto the record the claim came from, such as its work
-- order. The claim needs a source, and the credits can't pass what the
-- manufacturer paid. Needs warranty.decide.
create or replace function "better_supabase"."credit_warranty_claim"(claim_id uuid, amount bigint, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
  v_note text := nullif(btrim(credit_warranty_claim.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = credit_warranty_claim.claim_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.decide'), false))) then
    raise exception 'not allowed to decide warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if v_row."source_id" is null then
    raise exception 'a credit goes back onto the record the claim came from; the claim has no source' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if credit_warranty_claim.amount is null or credit_warranty_claim.amount <= 0
      or coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0) + credit_warranty_claim.amount > v_row."received_amount" then
    raise exception 'a credit is above 0 and the credits stay within what the manufacturer paid' using errcode = '22023', hint = 'WARRANTY_CREDIT_INVALID';
  end if;
  begin
    insert into "better_supabase"."warranty_claim_credits" ("org_id", "claim_id", "source_type", "source_id", "amount", "currency", "note", "created_by")
    values (v_row."org_id", v_row."id", v_row."source_type", v_row."source_id", credit_warranty_claim.amount, v_row."currency", v_note, auth.uid());
  exception when check_violation then
    raise exception 'a note is 1 to 500 characters' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end;
  null;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."org_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) from public, anon;
grant execute on function "better_supabase"."credit_warranty_claim"(uuid, bigint, text) to authenticated, service_role;

-- The credits booked back onto one record, such as a work order, oldest
-- first. Needs warranty.read.
create or replace function "better_supabase"."list_warranty_credits"(tenant uuid, source_type text, source_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_credits.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_credits.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', k."id", 'claimId', k."claim_id", 'sourceType', k."source_type", 'sourceId', k."source_id", 'amount', k."amount"::text, 'currency', k."currency", 'note', k."note", 'createdAt', k."created_at") order by k."created_at", k."id")
    from "better_supabase"."warranty_claim_credits" k
    where k."org_id" = list_warranty_credits.tenant and k."source_type" = list_warranty_credits.source_type and k."source_id" = list_warranty_credits.source_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_warranty_credits"(uuid, text, text) to authenticated, service_role;


-- A claim by id. Needs warranty.read.
create or replace function "better_supabase"."get_warranty_claim"(claim_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."warranty_claims";
begin
  select * into v_row from "better_supabase"."warranty_claims" x where x."id" = get_warranty_claim.claim_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'warranty.read'), false))) then
    raise exception 'no such warranty claim' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'organizationId', v_row."org_id",
    'title', v_row."title",
    'assetId', v_row."asset_id",
    'supplierId', v_row."supplier_id",
    'manufacturer', v_row."manufacturer",
    'amount', v_row."amount"::text,
    'currency', v_row."currency",
    'status', v_row."status",
    'decision', v_row."decision",
    'decidedAt', v_row."decided_at",
    'decidedBy', v_row."decided_by",
    'reference', v_row."reference",
    'sourceType', v_row."source_type",
    'sourceId', v_row."source_id",
    'approvedAmount', v_row."approved_amount"::text,
    'receivedAmount', v_row."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = v_row."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = v_row."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = v_row."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_warranty_claim"(uuid) from public, anon;
grant execute on function "better_supabase"."get_warranty_claim"(uuid) to authenticated, service_role;

-- Claims of an organization, newest first. filters is { status, assetId (each a
-- value or a list of them), sort, direction, facet, count, limit, after,
-- paged, total, totalCap } (ADR 0749).
-- Needs warranty.read.
create or replace function "better_supabase"."list_warranty_claims"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_warranty_claims.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_warranty_claims.tenant is not null and coalesce(better_supabase.can('tenant', list_warranty_claims.tenant, 'warranty.read'), false))) then
    raise exception 'not allowed to read warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'status') = 'array' then v_filters -> 'status' else jsonb_build_array(v_filters -> 'status') end) s
    where s not in ('draft', 'submitted', 'approved', 'denied', 'closed')
  ) then
    raise exception 'status is not a warranty status' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'assetId') = 'array' then v_filters -> 'assetId' else jsonb_build_array(v_filters -> 'assetId') end) s
    where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  ) then
    raise exception 'assetId must be a uuid' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'WARRANTY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
      select 1 from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'amount') then
    raise exception 'sort is one of createdAt, amount' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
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
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (x."amount", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."amount" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'WARRANTY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'title', x."title",
    'assetId', x."asset_id",
    'supplierId', x."supplier_id",
    'manufacturer', x."manufacturer",
    'amount', x."amount"::text,
    'currency', x."currency",
    'status', x."status",
    'decision', x."decision",
    'decidedAt', x."decided_at",
    'decidedBy', x."decided_by",
    'reference', x."reference",
    'sourceType', x."source_type",
    'sourceId', x."source_id",
    'approvedAmount', x."approved_amount"::text,
    'receivedAmount', x."received_amount"::text,
    'creditedAmount', coalesce((select sum(k."amount") from "better_supabase"."warranty_claim_credits" k where k."claim_id" = x."id"), 0)::text,
    'feedback', coalesce((
    select jsonb_agg(jsonb_build_object('id', b."id", 'status', b."status", 'message', b."message", 'reference', b."reference", 'recordedBy', b."recorded_by", 'createdAt', b."created_at") order by b."created_at", b."id")
    from "better_supabase"."warranty_claim_feedback" b where b."claim_id" = x."id"
  ), '[]'::jsonb),
    'lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', l."id", 'kind', l."kind", 'description', l."description", 'quantity', l."quantity"::text, 'amount', l."amount"::text, 'serial', l."serial", 'labourCode', l."labour_code", 'labourMinutes', l."labour_minutes") order by l."position", l."id")
    from "better_supabase"."warranty_claim_lines" l where l."claim_id" = x."id"
  ), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
        and (v_after is null or (
          x."amount" <= (v_after ->> 0)::bigint
          and (
            (x."amount" < (v_after ->> 0)::bigint)
            or (x."amount" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."amount" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."warranty_claims" x
      where x."org_id" = list_warranty_claims.tenant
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
        v_filters -> 'assetId' is not null
        and jsonb_typeof(v_filters -> 'assetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'assetId') = 'array'
          and jsonb_array_length(v_filters -> 'assetId') = 0
        )
      )
      or x."asset_id" = any((case
        when jsonb_typeof(v_filters -> 'assetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'assetId'))
        else array[v_filters ->> 'assetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'sourceId' is not null
        and jsonb_typeof(v_filters -> 'sourceId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'sourceId') = 'array'
          and jsonb_array_length(v_filters -> 'sourceId') = 0
        )
      )
      or (x."source_id")::text = any((case
        when jsonb_typeof(v_filters -> 'sourceId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'sourceId'))
        else array[v_filters ->> 'sourceId']
      end)::text[])
    )
        and (v_search is null or x."title" ilike v_search or x."reference" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_warranty_claims"(uuid, jsonb) to authenticated, service_role;


-- B12: warranty claim lines approved amount, coverage decision link, invoice_warranty_claim
alter table "better_supabase"."warranty_claim_lines"
  add column approved_amount numeric,
  add column coverage_decision_id uuid,
  add column source_type text,
  add column source_id uuid;

alter table "better_supabase"."warranty_claims"
  add column supplier_invoice_id uuid;

create or replace function "better_supabase"."invoice_warranty_claim"(
  claim uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row "better_supabase"."warranty_claims"%rowtype;
  _approved numeric;
begin
  select * into _row from "better_supabase"."warranty_claims" where id = claim;
  if not found then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."org_id", 'warranty.read'), false)) then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'WARRANTY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."org_id", 'warranty.write'), false)) then
    raise exception 'not allowed to invoice warranty claims' using errcode = '42501', hint = 'WARRANTY_FORBIDDEN';
  end if;
  select coalesce(sum(coalesce(approved_amount, amount, 0)), 0) into _approved
  from "better_supabase"."warranty_claim_lines"
  where claim_id = claim;
  return jsonb_build_object(
    'claimId', claim,
    'approvedAmount', _approved,
    'supplierInvoiceId', _row.supplier_invoice_id
  );
end;
$$;
create trigger bsb_transition_warranty_claim before insert or update of "status" on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_transition_warranty_claim();
create trigger bsb_insert_status_warranty_claim before insert on "better_supabase"."warranty_claims"
for each row execute function better_supabase.bsb_insert_status_warranty_claim();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claims" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claims" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claims" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claims" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_lines" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_lines" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_lines" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_lines" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_feedback" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_feedback" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_feedback" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_feedback" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."warranty_claim_credits" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('warranty.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."warranty_claim_credits" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."warranty_claim_credits" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."warranty_claim_credits" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."warranty_claims"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_161_warranty.sql
-- better-supabase module: warranty
-- @bsb-block-data warranty
-- @bsb-hash sha256:f11159a06fcec26c962185d484ef4eeef74da44d79c26701a0fff694ecbc7990
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('warranty', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
