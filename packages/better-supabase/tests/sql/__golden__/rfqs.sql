-- ==== alone: schema supabase/schemas/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block rfqs@1 managed
-- @bsb-hash sha256:68e989c62d8014da327408eb8f2023585f8fe69cb59d5316919ca2334579df22
-- Requests for quotation to invited suppliers, their quotes per line, a side by side comparison and an award that marks the winner and can create the purchase order.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Requests for quotation: lines to price, invited suppliers, their quotes, a
-- comparison and an award that can create the purchase order.

-- A request for quotation sent to suppliers. The number is RFQ-1, RFQ-2 and so
-- on, or the numbering block's format. awarded_quote_id and purchase_order_id
-- are set when the request is awarded.
create table "better_supabase"."rfqs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_rfqs_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'draft' constraint bsb_rfqs_status_check check ("status" in ('draft', 'open', 'closed', 'awarded', 'cancelled')),
  "currency" text not null constraint bsb_rfqs_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "due_at" timestamptz,
  "notes" text constraint bsb_rfqs_notes_check check ("notes" is null or length("notes") <= 4000),
  "awarded_quote_id" uuid,
  "purchase_order_id" uuid,
  "cancel_reason" text constraint bsb_rfqs_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 500),
  "opened_at" timestamptz,
  "closed_at" timestamptz,
  "awarded_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "sequence")
);
create index "rfqs_list_idx" on "better_supabase"."rfqs" ("tenant_id", "sequence" desc, "id");
create index "rfqs_status_idx" on "better_supabase"."rfqs" ("tenant_id", "status");
alter table "better_supabase"."rfqs" enable row level security;
revoke all on "better_supabase"."rfqs" from public, anon, authenticated;
grant select on "better_supabase"."rfqs" to authenticated;
grant all on "better_supabase"."rfqs" to service_role;
create policy bsb_rfqs_read on "better_supabase"."rfqs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- What is requested: a description, optionally a product variant of the
-- inventory block (needed to award into a purchase order), and a quantity.
create table "better_supabase"."rfq_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "ordinal" integer not null constraint bsb_rfq_lines_ordinal_check check ("ordinal" > 0),
  "description" text not null constraint bsb_rfq_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "variant_id" uuid,
  "quantity" numeric not null constraint bsb_rfq_lines_quantity_check check ("quantity" > 0),
  "unit" text constraint bsb_rfq_lines_unit_check check ("unit" is null or length("unit") <= 40),
  unique ("rfq_id", "ordinal")
);
alter table "better_supabase"."rfq_lines" enable row level security;
revoke all on "better_supabase"."rfq_lines" from public, anon, authenticated;
grant select on "better_supabase"."rfq_lines" to authenticated;
grant all on "better_supabase"."rfq_lines" to service_role;
create policy bsb_rfq_lines_read on "better_supabase"."rfq_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier invited to quote. supplier_type and supplier_id name a contacts
-- party (or another config.recordTypes record without the contacts block).
create table "better_supabase"."rfq_suppliers" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "supplier_type" text not null constraint bsb_rfq_suppliers_supplier_type_check check (length("supplier_type") >= 1 and length("supplier_type") <= 100),
  "supplier_id" text not null constraint bsb_rfq_suppliers_supplier_id_check check (length("supplier_id") >= 1 and length("supplier_id") <= 200),
  "status" text not null default 'invited' constraint bsb_rfq_suppliers_status_check check ("status" in ('invited', 'declined', 'quoted')),
  "invited_at" timestamptz not null default now(),
  "responded_at" timestamptz,
  unique ("rfq_id", "supplier_type", "supplier_id")
);
alter table "better_supabase"."rfq_suppliers" enable row level security;
revoke all on "better_supabase"."rfq_suppliers" from public, anon, authenticated;
grant select on "better_supabase"."rfq_suppliers" to authenticated;
grant all on "better_supabase"."rfq_suppliers" to service_role;
create policy bsb_rfq_suppliers_read on "better_supabase"."rfq_suppliers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier's answer. One quote per invitation; recording again replaces its
-- prices and raises the revision. total_amount is minor units of the request's
-- currency.
create table "better_supabase"."rfq_quotes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "invitation_id" uuid not null references "better_supabase"."rfq_suppliers" ("id") on delete cascade,
  "status" text not null default 'submitted' constraint bsb_rfq_quotes_status_check check ("status" in ('submitted', 'withdrawn', 'awarded', 'rejected')),
  "total_amount" bigint not null constraint bsb_rfq_quotes_total_amount_check check ("total_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quotes_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  "valid_until" date,
  "notes" text constraint bsb_rfq_quotes_notes_check check ("notes" is null or length("notes") <= 4000),
  "revision" integer not null default 1,
  "submitted_by" uuid,
  "submitted_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("rfq_id", "invitation_id")
);
create index "rfq_quotes_invitation_idx" on "better_supabase"."rfq_quotes" ("invitation_id");
alter table "better_supabase"."rfq_quotes" enable row level security;
revoke all on "better_supabase"."rfq_quotes" from public, anon, authenticated;
grant select on "better_supabase"."rfq_quotes" to authenticated;
grant all on "better_supabase"."rfq_quotes" to service_role;
create policy bsb_rfq_quotes_read on "better_supabase"."rfq_quotes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- The unit price of one requested line in a quote, in minor units. A quote
-- need not price every line, but only a complete quote can be awarded.
create table "better_supabase"."rfq_quote_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "quote_id" uuid not null references "better_supabase"."rfq_quotes" ("id") on delete cascade,
  "line_id" uuid not null references "better_supabase"."rfq_lines" ("id") on delete cascade,
  "unit_amount" bigint not null constraint bsb_rfq_quote_lines_unit_amount_check check ("unit_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quote_lines_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  unique ("quote_id", "line_id")
);
create index "rfq_quote_lines_line_idx" on "better_supabase"."rfq_quote_lines" ("line_id");
alter table "better_supabase"."rfq_quote_lines" enable row level security;
revoke all on "better_supabase"."rfq_quote_lines" from public, anon, authenticated;
grant select on "better_supabase"."rfq_quote_lines" to authenticated;
grant all on "better_supabase"."rfq_quote_lines" to service_role;
create policy bsb_rfq_quote_lines_read on "better_supabase"."rfq_quote_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));


-- Creates a draft request for quotation and numbers it (RFQ-1, or the
-- numbering block's format for rfq). input is { title, currency, dueAt, notes };
-- currency is an ISO 4217 code. lines is [{ description, variantId, quantity,
-- unit }]; a variantId (inventory) is only needed to award into a purchase
-- order. Needs rfqs.write.
create or replace function "better_supabase"."create_rfq"(tenant uuid, input jsonb, lines jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_seq bigint;
  v_number text;
  v_input jsonb := coalesce(create_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_rfq.tenant is not null and coalesce(better_supabase.can('tenant', create_rfq.tenant, 'rfqs.write'), false))) then
    raise exception 'not allowed to create requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_create"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using create_rfq.tenant, create_rfq.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant;
      v_number := 'RFQ-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant;
  v_number := 'RFQ-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."rfqs" ("tenant_id", "number", "sequence", "title", "currency", "due_at", "notes", "created_by")
    values (create_rfq.tenant, v_number, v_seq, trim(v_input ->> 'title'), upper(trim(v_input ->> 'currency')),
      (v_input ->> 'dueAt')::timestamptz, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if jsonb_typeof(create_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(create_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'create_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select create_rfq.tenant, v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(create_rfq.lines) with ordinality as t(e, ord);
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Changes a draft: input is the same object as create_rfq (omitted keys stay),
-- lines replaces every line when given. Needs rfqs.write.
create or replace function "better_supabase"."update_rfq"(rfq_id uuid, input jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_input jsonb := coalesce(update_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = update_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can change' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    update "better_supabase"."rfqs" x set
      "title" = coalesce(trim(v_input ->> 'title'), x."title"),
      "currency" = coalesce(upper(trim(v_input ->> 'currency')), x."currency"),
      "due_at" = case when v_input ? 'dueAt' then (v_input ->> 'dueAt')::timestamptz else x."due_at" end,
      "notes" = case when v_input ? 'notes' then nullif(trim(v_input ->> 'notes'), '') else x."notes" end,
      "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if update_rfq.lines is not null then
    if jsonb_typeof(update_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(update_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'update_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
    delete from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id";
    begin
      insert into "better_supabase"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select v_row."tenant_id", v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(update_rfq.lines) with ordinality as t(e, ord);
    exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
      raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
    end;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- One request with its lines, invited suppliers and quotes (each with its
-- prices).
create or replace function "better_supabase"."get_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = get_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rfq"(uuid) to authenticated, service_role;

-- Requests, newest first. filters is { status (a value or a list of them), sort,
-- direction, facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rfqs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rfqs.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_rfqs.tenant is not null and coalesce(better_supabase.can('tenant', list_rfqs.tenant, 'rfqs.read'), false))) then
    raise exception 'not allowed to read requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'RFQ_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'dueAt') then
    raise exception 'sort is one of number, dueAt' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rfqs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rfqs"(uuid, jsonb) to authenticated, service_role;

-- Invites a supplier to quote on a draft or open request. With the contacts
-- block the supplier must be a company or person that holds the supplier role
-- and is not blocked. Needs rfqs.write.
create or replace function "better_supabase"."invite_rfq_supplier"(rfq_id uuid, supplier_type text, supplier_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = invite_rfq_supplier.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to invite suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'open') then
    raise exception 'suppliers can only be invited while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(invite_rfq_supplier.supplier_type), '') = '' or coalesce(trim(invite_rfq_supplier.supplier_id), '') = '' then
    raise exception 'a supplier needs a type and an id' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_suppliers" ("tenant_id", "rfq_id", "supplier_type", "supplier_id")
    values (v_row."tenant_id", v_row."id", trim(invite_rfq_supplier.supplier_type), trim(invite_rfq_supplier.supplier_id))
    returning * into v_invitation;
  exception when unique_violation then
    raise exception 'this supplier is already invited' using errcode = '22023', hint = 'RFQ_INVALID';
  when check_violation then
    raise exception 'a supplier needs a type of up to 100 and an id of up to 200 characters' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) to authenticated, service_role;

-- Records that an invited supplier will not quote. Needs rfqs.write.
create or replace function "better_supabase"."decline_rfq_supplier"(invitation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_invitation "better_supabase"."rfq_suppliers";
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" x where x."id" = decline_rfq_supplier.invitation_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change invited suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select r."status" into v_status from "better_supabase"."rfqs" r where r."id" = v_invitation."rfq_id";
  if v_status not in ('draft', 'open') then
    raise exception 'a supplier can only decline while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if v_invitation."status" <> 'invited' then
    raise exception 'only a supplier that has not quoted can decline' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_suppliers" x set "status" = 'declined', "responded_at" = now()
  where x."id" = v_invitation."id" returning * into v_invitation;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."decline_rfq_supplier"(uuid) from public, anon;
grant execute on function "better_supabase"."decline_rfq_supplier"(uuid) to authenticated, service_role;

-- Opens a draft for quotes. It needs at least one line and one invited
-- supplier. Needs rfqs.write.
create or replace function "better_supabase"."open_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = open_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to open requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can be opened' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if not exists (select 1 from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id")
    or not exists (select 1 from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id") then
    raise exception 'a request needs a line and an invited supplier before it opens' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'open', "opened_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."open_rfq"(uuid) to authenticated, service_role;

-- Stops taking quotes on an open request so the quotes can be compared and
-- one awarded. Needs rfqs.write.
create or replace function "better_supabase"."close_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = close_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to close requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'only an open request can be closed' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."close_rfq"(uuid) to authenticated, service_role;

-- Cancels a request that is not awarded and says why. Needs rfqs.manage.
create or replace function "better_supabase"."cancel_rfq"(rfq_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = cancel_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to cancel requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" in ('awarded', 'cancelled') then
    raise exception 'an awarded or cancelled request cannot be cancelled' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(cancel_rfq.reason), '') = '' or length(cancel_rfq.reason) > 500 then
    raise exception 'a reason of 1 to 500 characters is required' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'cancelled', "cancel_reason" = trim(cancel_rfq.reason), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rfq"(uuid, text) from public, anon;
grant execute on function "better_supabase"."cancel_rfq"(uuid, text) to authenticated, service_role;


-- Records a supplier's quote, or replaces its earlier one (the revision goes
-- up). input is { leadTimeDays, validUntil, notes }; lines is [{ lineId,
-- unitAmount, leadTimeDays }] with unitAmount in minor units of the request's
-- currency. The request must be open and the supplier invited. The total is
-- the sum of unit amount times quantity. Needs rfqs.write.
create or replace function "better_supabase"."record_rfq_quote"(rfq_id uuid, invitation_id uuid, input jsonb, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
  v_quote "better_supabase"."rfq_quotes";
  v_input jsonb := coalesce(record_rfq_quote.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = record_rfq_quote.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to record quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'quotes can only be recorded on an open request' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" y
  where y."id" = record_rfq_quote.invitation_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if v_invitation."status" = 'declined' then
    raise exception 'this supplier declined to quote' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if jsonb_typeof(record_rfq_quote.lines) is distinct from 'array' or jsonb_array_length(record_rfq_quote.lines) = 0
    or exists (
      select 1 from jsonb_array_elements(record_rfq_quote.lines) e
      where jsonb_typeof(e) is distinct from 'object'
        or coalesce(e ->> 'lineId', '') !~ '^[0-9a-fA-F-]{36}$'
        or coalesce(e ->> 'unitAmount', '') !~ '^[0-9]{1,18}$'
    )
    or (select count(distinct e ->> 'lineId') from jsonb_array_elements(record_rfq_quote.lines) e) <> jsonb_array_length(record_rfq_quote.lines) then
    raise exception 'lines must be a non-empty list with a unique lineId and a unitAmount in minor units each' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_rfq_quote.lines) e
    where not exists (select 1 from "better_supabase"."rfq_lines" y where y."id" = (e ->> 'lineId')::uuid and y."rfq_id" = v_row."id")
  ) then
    raise exception 'a lineId is not a line of this request' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_quote_record"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using record_rfq_quote.rfq_id, record_rfq_quote.input;
    end if;
  end;
  begin
    select * into v_quote from "better_supabase"."rfq_quotes" y
    where y."rfq_id" = v_row."id" and y."invitation_id" = v_invitation."id" for update;
    if found then
      delete from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id";
      update "better_supabase"."rfq_quotes" y set "status" = 'submitted', "total_amount" = 0,
        "lead_time_days" = (v_input ->> 'leadTimeDays')::integer, "valid_until" = (v_input ->> 'validUntil')::date,
        "notes" = nullif(trim(v_input ->> 'notes'), ''), "revision" = y."revision" + 1,
        "submitted_by" = auth.uid(), "submitted_at" = now(), "updated_at" = now()
      where y."id" = v_quote."id" returning * into v_quote;
    else
      insert into "better_supabase"."rfq_quotes" ("tenant_id", "rfq_id", "invitation_id", "total_amount", "lead_time_days", "valid_until", "notes", "submitted_by")
      values (v_row."tenant_id", v_row."id", v_invitation."id", 0, (v_input ->> 'leadTimeDays')::integer,
        (v_input ->> 'validUntil')::date, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
      returning * into v_quote;
    end if;
    insert into "better_supabase"."rfq_quote_lines" ("tenant_id", "quote_id", "line_id", "unit_amount", "lead_time_days")
    select v_row."tenant_id", v_quote."id", (e ->> 'lineId')::uuid, (e ->> 'unitAmount')::bigint, (e ->> 'leadTimeDays')::integer
    from jsonb_array_elements(record_rfq_quote.lines) e;
    update "better_supabase"."rfq_quotes" y set "total_amount" = coalesce((
      select round(sum(z."unit_amount" * ln."quantity"))::bigint
      from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_lines" ln on ln."id" = z."line_id" where z."quote_id" = y."id"
    ), 0)
    where y."id" = v_quote."id" returning * into v_quote;
  exception when check_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    raise exception 'a quote needs a leadTimeDays of zero or more, a valid validUntil, notes of up to 4000 and unit amounts in minor units' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  update "better_supabase"."rfq_suppliers" y set "status" = 'quoted', "responded_at" = now() where y."id" = v_invitation."id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_quote_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_quote."id";
    end if;
  end;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at") || jsonb_build_object('lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a submitted quote of an open request; the supplier can quote
-- again. Needs rfqs.write.
create or replace function "better_supabase"."withdraw_rfq_quote"(quote_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_quote "better_supabase"."rfq_quotes";
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = withdraw_rfq_quote.quote_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to withdraw quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id";
  if v_row."status" <> 'open' or v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote of an open request can be withdrawn' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = 'withdrawn', "updated_at" = now()
  where y."id" = v_quote."id" returning * into v_quote;
  update "better_supabase"."rfq_suppliers" y set "status" = 'invited' where y."id" = v_quote."invitation_id";
  null;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at");
end;
$$;
revoke execute on function "better_supabase"."withdraw_rfq_quote"(uuid) from public, anon;
grant execute on function "better_supabase"."withdraw_rfq_quote"(uuid) to authenticated, service_role;

-- The quotes side by side. lines has one entry per requested line with every
-- live quote's unit price and line total (lowest marks the best price); quotes
-- has one entry per live quote with its total, whether it prices every line
-- (complete) and whether it is the lowest complete total. Amounts are minor
-- units as text.
create or replace function "better_supabase"."compare_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = compare_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'currency', v_row."currency", 'rfqId', v_row."id",
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'lineId', ln."id", 'ordinal', ln."ordinal", 'description', ln."description", 'quantity', ln."quantity",
        'offers', coalesce((
          select jsonb_agg(jsonb_build_object(
            'quoteId', y."id", 'invitationId', y."invitation_id", 'unitAmount', z."unit_amount"::text,
            'lineTotal', round(z."unit_amount" * ln."quantity")::bigint::text,
            'leadTimeDays', coalesce(z."lead_time_days", y."lead_time_days"),
            'lowest', z."unit_amount" = (
              select min(z2."unit_amount") from "better_supabase"."rfq_quote_lines" z2 join "better_supabase"."rfq_quotes" y2 on y2."id" = z2."quote_id"
              where z2."line_id" = ln."id" and y2."status" in ('submitted', 'awarded')
            )
          ) order by z."unit_amount", y."submitted_at", y."id")
          from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_quotes" y on y."id" = z."quote_id"
          where z."line_id" = ln."id" and y."status" in ('submitted', 'awarded')
        ), '[]'::jsonb)
      ) order by ln."ordinal")
      from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id"
    ), '[]'::jsonb),
    'quotes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'quoteId', c.id, 'invitationId', c.invitation_id, 'supplierType', c.supplier_type, 'supplierId', c.supplier_id,
        'status', c.status, 'total', c.total::text, 'leadTimeDays', c.lead_time_days, 'validUntil', c.valid_until,
        'complete', c.complete,
        'lowest', c.complete and c.total = c.best
      ) order by c.total, c.submitted_at, c.id)
      from (
        select d.*, min(d.total) filter (where d.complete) over () as best
        from (
        select y."id" as id, y."invitation_id" as invitation_id, i."supplier_type" as supplier_type,
          i."supplier_id" as supplier_id, y."status" as status, y."total_amount" as total,
          y."lead_time_days" as lead_time_days, y."valid_until" as valid_until, y."submitted_at" as submitted_at,
          (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id")
            = (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") as complete
        from "better_supabase"."rfq_quotes" y join "better_supabase"."rfq_suppliers" i on i."id" = y."invitation_id"
        where y."rfq_id" = v_row."id" and y."status" in ('submitted', 'awarded')
        ) d
      ) c
    ), '[]'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."compare_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."compare_rfq"(uuid) to authenticated, service_role;

-- Awards a closed or open request to one complete quote: the quote becomes
-- awarded, the other live quotes rejected and the request awarded. With a
-- location (and the inventory block) a draft purchase order for the quote's
-- supplier and prices is created and its id kept on the request; every line
-- then needs a variantId. Needs rfqs.manage and, for the purchase order, the
-- inventory purchase permission.
-- @bsb-human-only
create or replace function "better_supabase"."award_rfq"(rfq_id uuid, quote_id uuid, location uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_quote "better_supabase"."rfq_quotes";
  v_invitation "better_supabase"."rfq_suppliers";
  v_order uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = award_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to award requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('open', 'closed') then
    raise exception 'only an open or closed request can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = award_rfq.quote_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id")
    <> (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") then
    raise exception 'only a quote that prices every line can be awarded' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_award"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using award_rfq.rfq_id, award_rfq.quote_id;
    end if;
  end;
  select * into v_invitation from "better_supabase"."rfq_suppliers" i where i."id" = v_quote."invitation_id";
  if award_rfq.location is not null then
    raise exception 'a location needs the purchase order functions of the inventory block to create a purchase order' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = case when y."id" = v_quote."id" then 'awarded' else 'rejected' end, "updated_at" = now()
  where y."rfq_id" = v_row."id" and y."status" = 'submitted';
  update "better_supabase"."rfqs" x set "status" = 'awarded', "awarded_quote_id" = v_quote."id", "purchase_order_id" = v_order,
    "awarded_at" = now(), "closed_at" = coalesce(x."closed_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;

  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_award"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) to authenticated, service_role;

-- The rfq status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'draft>open' then 'open'
        when 'open>closed' then 'close'
        when 'open>awarded' then 'award'
        when 'closed>awarded' then 'award'
        when 'draft>cancelled' then 'cancel'
        when 'open>cancelled' then 'cancel'
        when 'closed>cancelled' then 'cancel'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award') or (v_move is null and v_to in ('awarded')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('open', 'close', 'award', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_status"() from public, anon, authenticated;
create trigger "bsb_rfq_status_guard" after update on "better_supabase"."rfqs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_status"();
create trigger "bsb_rfq_status_insert_guard" after insert on "better_supabase"."rfqs"
for each row when (new."status"::text in ('awarded'))
execute function "better_supabase"."guard_rfq_status"();

-- The rfq_quote status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_quote_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'withdrawn>submitted' then 'resubmit'
        when 'submitted>withdrawn' then 'withdraw'
        when 'submitted>awarded' then 'award'
        when 'submitted>rejected' then 'reject'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award', 'reject') or (v_move is null and v_to in ('awarded', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq quote can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('award', 'reject') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_quote_status"() from public, anon, authenticated;
create trigger "bsb_rfq_quote_status_guard" after update on "better_supabase"."rfq_quotes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_quote_status"();
create trigger "bsb_rfq_quote_status_insert_guard" after insert on "better_supabase"."rfq_quotes"
for each row when (new."status"::text in ('awarded', 'rejected'))
execute function "better_supabase"."guard_rfq_quote_status"();

-- The rfq_supplier status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_supplier_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'invited>quoted' then 'quote'
        when 'invited>declined' then 'decline'
        when 'quoted>invited' then 'withdraw'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq supplier can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_supplier_status"() from public, anon, authenticated;
create trigger "bsb_rfq_supplier_status_guard" after update on "better_supabase"."rfq_suppliers"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_supplier_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rfqs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfqs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfqs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfqs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_suppliers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_suppliers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_suppliers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_suppliers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quotes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quotes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quotes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quotes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quote_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quote_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quote_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quote_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "rfq_lines_tenant_idx" on "better_supabase"."rfq_lines" ("tenant_id");
create index "rfq_suppliers_tenant_idx" on "better_supabase"."rfq_suppliers" ("tenant_id");
create index "rfq_quotes_tenant_idx" on "better_supabase"."rfq_quotes" ("tenant_id");
create index "rfq_quote_lines_tenant_idx" on "better_supabase"."rfq_quote_lines" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."rfqs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rfq_quotes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block-data rfqs
-- @bsb-hash sha256:4f060bda0baa0954c3319bfb338686aa96c7946ee6b9106908b1bba5bf406eaa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rfqs', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block rfqs@1 managed
-- @bsb-hash sha256:15b3008b3904b89cb6275efd326a8d694051a5abc9c7420c6f896dff53d8fc5a
-- Requests for quotation to invited suppliers, their quotes per line, a side by side comparison and an award that marks the winner and can create the purchase order.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Requests for quotation: lines to price, invited suppliers, their quotes, a
-- comparison and an award that can create the purchase order.

-- A request for quotation sent to suppliers. The number is RFQ-1, RFQ-2 and so
-- on, or the numbering block's format. awarded_quote_id and purchase_order_id
-- are set when the request is awarded.
create table "better_supabase"."rfqs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_rfqs_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'draft' constraint bsb_rfqs_status_check check ("status" in ('draft', 'open', 'closed', 'awarded', 'cancelled')),
  "currency" text not null constraint bsb_rfqs_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "due_at" timestamptz,
  "notes" text constraint bsb_rfqs_notes_check check ("notes" is null or length("notes") <= 4000),
  "awarded_quote_id" uuid,
  "purchase_order_id" uuid,
  "cancel_reason" text constraint bsb_rfqs_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 500),
  "opened_at" timestamptz,
  "closed_at" timestamptz,
  "awarded_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "sequence")
);
create index "rfqs_list_idx" on "better_supabase"."rfqs" ("tenant_id", "sequence" desc, "id");
create index "rfqs_status_idx" on "better_supabase"."rfqs" ("tenant_id", "status");
alter table "better_supabase"."rfqs" enable row level security;
revoke all on "better_supabase"."rfqs" from public, anon, authenticated;
grant select on "better_supabase"."rfqs" to authenticated;
grant all on "better_supabase"."rfqs" to service_role;
create policy bsb_rfqs_read on "better_supabase"."rfqs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- What is requested: a description, optionally a product variant of the
-- inventory block (needed to award into a purchase order), and a quantity.
create table "better_supabase"."rfq_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "ordinal" integer not null constraint bsb_rfq_lines_ordinal_check check ("ordinal" > 0),
  "description" text not null constraint bsb_rfq_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "variant_id" uuid,
  "quantity" numeric not null constraint bsb_rfq_lines_quantity_check check ("quantity" > 0),
  "unit" text constraint bsb_rfq_lines_unit_check check ("unit" is null or length("unit") <= 40),
  unique ("rfq_id", "ordinal")
);
alter table "better_supabase"."rfq_lines" enable row level security;
revoke all on "better_supabase"."rfq_lines" from public, anon, authenticated;
grant select on "better_supabase"."rfq_lines" to authenticated;
grant all on "better_supabase"."rfq_lines" to service_role;
create policy bsb_rfq_lines_read on "better_supabase"."rfq_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier invited to quote. supplier_type and supplier_id name a contacts
-- party (or another config.recordTypes record without the contacts block).
create table "better_supabase"."rfq_suppliers" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "supplier_type" text not null constraint bsb_rfq_suppliers_supplier_type_check check (length("supplier_type") >= 1 and length("supplier_type") <= 100),
  "supplier_id" text not null constraint bsb_rfq_suppliers_supplier_id_check check (length("supplier_id") >= 1 and length("supplier_id") <= 200),
  "status" text not null default 'invited' constraint bsb_rfq_suppliers_status_check check ("status" in ('invited', 'declined', 'quoted')),
  "invited_at" timestamptz not null default now(),
  "responded_at" timestamptz,
  unique ("rfq_id", "supplier_type", "supplier_id")
);
alter table "better_supabase"."rfq_suppliers" enable row level security;
revoke all on "better_supabase"."rfq_suppliers" from public, anon, authenticated;
grant select on "better_supabase"."rfq_suppliers" to authenticated;
grant all on "better_supabase"."rfq_suppliers" to service_role;
create policy bsb_rfq_suppliers_read on "better_supabase"."rfq_suppliers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier's answer. One quote per invitation; recording again replaces its
-- prices and raises the revision. total_amount is minor units of the request's
-- currency.
create table "better_supabase"."rfq_quotes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "invitation_id" uuid not null references "better_supabase"."rfq_suppliers" ("id") on delete cascade,
  "status" text not null default 'submitted' constraint bsb_rfq_quotes_status_check check ("status" in ('submitted', 'withdrawn', 'awarded', 'rejected')),
  "total_amount" bigint not null constraint bsb_rfq_quotes_total_amount_check check ("total_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quotes_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  "valid_until" date,
  "notes" text constraint bsb_rfq_quotes_notes_check check ("notes" is null or length("notes") <= 4000),
  "revision" integer not null default 1,
  "submitted_by" uuid,
  "submitted_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("rfq_id", "invitation_id")
);
create index "rfq_quotes_invitation_idx" on "better_supabase"."rfq_quotes" ("invitation_id");
alter table "better_supabase"."rfq_quotes" enable row level security;
revoke all on "better_supabase"."rfq_quotes" from public, anon, authenticated;
grant select on "better_supabase"."rfq_quotes" to authenticated;
grant all on "better_supabase"."rfq_quotes" to service_role;
create policy bsb_rfq_quotes_read on "better_supabase"."rfq_quotes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- The unit price of one requested line in a quote, in minor units. A quote
-- need not price every line, but only a complete quote can be awarded.
create table "better_supabase"."rfq_quote_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "quote_id" uuid not null references "better_supabase"."rfq_quotes" ("id") on delete cascade,
  "line_id" uuid not null references "better_supabase"."rfq_lines" ("id") on delete cascade,
  "unit_amount" bigint not null constraint bsb_rfq_quote_lines_unit_amount_check check ("unit_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quote_lines_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  unique ("quote_id", "line_id")
);
create index "rfq_quote_lines_line_idx" on "better_supabase"."rfq_quote_lines" ("line_id");
alter table "better_supabase"."rfq_quote_lines" enable row level security;
revoke all on "better_supabase"."rfq_quote_lines" from public, anon, authenticated;
grant select on "better_supabase"."rfq_quote_lines" to authenticated;
grant all on "better_supabase"."rfq_quote_lines" to service_role;
create policy bsb_rfq_quote_lines_read on "better_supabase"."rfq_quote_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));


-- Creates a draft request for quotation and numbers it (RFQ-1, or the
-- numbering block's format for rfq). input is { title, currency, dueAt, notes };
-- currency is an ISO 4217 code. lines is [{ description, variantId, quantity,
-- unit }]; a variantId (inventory) is only needed to award into a purchase
-- order. Needs rfqs.write.
create or replace function "better_supabase"."create_rfq"(tenant uuid, input jsonb, lines jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_seq bigint;
  v_number text;
  v_input jsonb := coalesce(create_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_rfq.tenant is not null and coalesce(better_supabase.can('tenant', create_rfq.tenant, 'rfqs.write'), false))) then
    raise exception 'not allowed to create requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_create"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using create_rfq.tenant, create_rfq.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant;
      v_number := 'RFQ-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant;
  v_number := 'RFQ-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."rfqs" ("tenant_id", "number", "sequence", "title", "currency", "due_at", "notes", "created_by")
    values (create_rfq.tenant, v_number, v_seq, trim(v_input ->> 'title'), upper(trim(v_input ->> 'currency')),
      (v_input ->> 'dueAt')::timestamptz, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if jsonb_typeof(create_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(create_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'create_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select create_rfq.tenant, v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(create_rfq.lines) with ordinality as t(e, ord);
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  perform "better_supabase".emit_event(
    'rfq.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id"),
    'rfqs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  perform better_supabase.audit_event(
    event_type => 'rfq.created',
    category => 'data',
    target_type => 'rfq',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'request for quotation created',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Changes a draft: input is the same object as create_rfq (omitted keys stay),
-- lines replaces every line when given. Needs rfqs.write.
create or replace function "better_supabase"."update_rfq"(rfq_id uuid, input jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_input jsonb := coalesce(update_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = update_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can change' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    update "better_supabase"."rfqs" x set
      "title" = coalesce(trim(v_input ->> 'title'), x."title"),
      "currency" = coalesce(upper(trim(v_input ->> 'currency')), x."currency"),
      "due_at" = case when v_input ? 'dueAt' then (v_input ->> 'dueAt')::timestamptz else x."due_at" end,
      "notes" = case when v_input ? 'notes' then nullif(trim(v_input ->> 'notes'), '') else x."notes" end,
      "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if update_rfq.lines is not null then
    if jsonb_typeof(update_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(update_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'update_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
    delete from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id";
    begin
      insert into "better_supabase"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select v_row."tenant_id", v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(update_rfq.lines) with ordinality as t(e, ord);
    exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
      raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
    end;
  end if;
  perform "better_supabase".emit_event(
    'rfq.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id"),
    'rfqs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  perform better_supabase.audit_event(
    event_type => 'rfq.updated',
    category => 'data',
    target_type => 'rfq',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'request for quotation updated',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- One request with its lines, invited suppliers and quotes (each with its
-- prices).
create or replace function "better_supabase"."get_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = get_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rfq"(uuid) to authenticated, service_role;

-- Requests, newest first. filters is { status (a value or a list of them), sort,
-- direction, facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rfqs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rfqs.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_rfqs.tenant is not null and coalesce(better_supabase.can('tenant', list_rfqs.tenant, 'rfqs.read'), false))) then
    raise exception 'not allowed to read requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'RFQ_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'dueAt') then
    raise exception 'sort is one of number, dueAt' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rfqs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rfqs"(uuid, jsonb) to authenticated, service_role;

-- Invites a supplier to quote on a draft or open request. With the contacts
-- block the supplier must be a company or person that holds the supplier role
-- and is not blocked. Needs rfqs.write.
create or replace function "better_supabase"."invite_rfq_supplier"(rfq_id uuid, supplier_type text, supplier_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = invite_rfq_supplier.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to invite suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'open') then
    raise exception 'suppliers can only be invited while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(invite_rfq_supplier.supplier_type), '') = '' or coalesce(trim(invite_rfq_supplier.supplier_id), '') = '' then
    raise exception 'a supplier needs a type and an id' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if not exists (select 1 from (select p."roles", p."supplier_status"
    from "better_supabase"."companies" p
    where p."id" = better_supabase.try_column_type(invite_rfq_supplier.supplier_id, (null::"better_supabase"."companies")."id")
      and p."tenant_id" = v_row."tenant_id"
      and p."merged_into" is null
    union all
    select p."roles", p."supplier_status"
    from "better_supabase"."people" p
    where p."id" = better_supabase.try_column_type(invite_rfq_supplier.supplier_id, (null::"better_supabase"."people")."id")
      and p."tenant_id" = v_row."tenant_id"
      and p."merged_into" is null) s(roles, status) where (s.roles is null or cardinality(s.roles) = 0 or 'supplier' = any(s.roles)) and s.status is distinct from 'blocked') then
    raise exception 'the supplier is not an active supplier in contacts' using errcode = '22023', hint = 'RFQ_SUPPLIER_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_suppliers" ("tenant_id", "rfq_id", "supplier_type", "supplier_id")
    values (v_row."tenant_id", v_row."id", trim(invite_rfq_supplier.supplier_type), trim(invite_rfq_supplier.supplier_id))
    returning * into v_invitation;
  exception when unique_violation then
    raise exception 'this supplier is already invited' using errcode = '22023', hint = 'RFQ_INVALID';
  when check_violation then
    raise exception 'a supplier needs a type of up to 100 and an id of up to 200 characters' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) to authenticated, service_role;

-- Records that an invited supplier will not quote. Needs rfqs.write.
create or replace function "better_supabase"."decline_rfq_supplier"(invitation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_invitation "better_supabase"."rfq_suppliers";
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" x where x."id" = decline_rfq_supplier.invitation_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change invited suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select r."status" into v_status from "better_supabase"."rfqs" r where r."id" = v_invitation."rfq_id";
  if v_status not in ('draft', 'open') then
    raise exception 'a supplier can only decline while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if v_invitation."status" <> 'invited' then
    raise exception 'only a supplier that has not quoted can decline' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_suppliers" x set "status" = 'declined', "responded_at" = now()
  where x."id" = v_invitation."id" returning * into v_invitation;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."decline_rfq_supplier"(uuid) from public, anon;
grant execute on function "better_supabase"."decline_rfq_supplier"(uuid) to authenticated, service_role;

-- Opens a draft for quotes. It needs at least one line and one invited
-- supplier. Needs rfqs.write.
create or replace function "better_supabase"."open_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = open_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to open requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can be opened' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if not exists (select 1 from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id")
    or not exists (select 1 from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id") then
    raise exception 'a request needs a line and an invited supplier before it opens' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'open', "opened_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event(
    'rfq.opened',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id"),
    'rfqs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  perform better_supabase.audit_event(
    event_type => 'rfq.opened',
    category => 'data',
    target_type => 'rfq',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'request for quotation opened',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."open_rfq"(uuid) to authenticated, service_role;

-- Stops taking quotes on an open request so the quotes can be compared and
-- one awarded. Needs rfqs.write.
create or replace function "better_supabase"."close_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = close_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to close requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'only an open request can be closed' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event(
    'rfq.closed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id"),
    'rfqs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  perform better_supabase.audit_event(
    event_type => 'rfq.closed',
    category => 'data',
    target_type => 'rfq',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'request for quotation closed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."close_rfq"(uuid) to authenticated, service_role;

-- Cancels a request that is not awarded and says why. Needs rfqs.manage.
create or replace function "better_supabase"."cancel_rfq"(rfq_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = cancel_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to cancel requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" in ('awarded', 'cancelled') then
    raise exception 'an awarded or cancelled request cannot be cancelled' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(cancel_rfq.reason), '') = '' or length(cancel_rfq.reason) > 500 then
    raise exception 'a reason of 1 to 500 characters is required' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'cancelled', "cancel_reason" = trim(cancel_rfq.reason), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event(
    'rfq.cancelled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id"),
    'rfqs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  perform better_supabase.audit_event(
    event_type => 'rfq.cancelled',
    category => 'data',
    target_type => 'rfq',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'request for quotation cancelled',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rfq"(uuid, text) from public, anon;
grant execute on function "better_supabase"."cancel_rfq"(uuid, text) to authenticated, service_role;


-- Records a supplier's quote, or replaces its earlier one (the revision goes
-- up). input is { leadTimeDays, validUntil, notes }; lines is [{ lineId,
-- unitAmount, leadTimeDays }] with unitAmount in minor units of the request's
-- currency. The request must be open and the supplier invited. The total is
-- the sum of unit amount times quantity. Needs rfqs.write.
create or replace function "better_supabase"."record_rfq_quote"(rfq_id uuid, invitation_id uuid, input jsonb, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
  v_quote "better_supabase"."rfq_quotes";
  v_input jsonb := coalesce(record_rfq_quote.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = record_rfq_quote.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to record quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'quotes can only be recorded on an open request' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" y
  where y."id" = record_rfq_quote.invitation_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if v_invitation."status" = 'declined' then
    raise exception 'this supplier declined to quote' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if jsonb_typeof(record_rfq_quote.lines) is distinct from 'array' or jsonb_array_length(record_rfq_quote.lines) = 0
    or exists (
      select 1 from jsonb_array_elements(record_rfq_quote.lines) e
      where jsonb_typeof(e) is distinct from 'object'
        or coalesce(e ->> 'lineId', '') !~ '^[0-9a-fA-F-]{36}$'
        or coalesce(e ->> 'unitAmount', '') !~ '^[0-9]{1,18}$'
    )
    or (select count(distinct e ->> 'lineId') from jsonb_array_elements(record_rfq_quote.lines) e) <> jsonb_array_length(record_rfq_quote.lines) then
    raise exception 'lines must be a non-empty list with a unique lineId and a unitAmount in minor units each' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_rfq_quote.lines) e
    where not exists (select 1 from "better_supabase"."rfq_lines" y where y."id" = (e ->> 'lineId')::uuid and y."rfq_id" = v_row."id")
  ) then
    raise exception 'a lineId is not a line of this request' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_quote_record"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using record_rfq_quote.rfq_id, record_rfq_quote.input;
    end if;
  end;
  begin
    select * into v_quote from "better_supabase"."rfq_quotes" y
    where y."rfq_id" = v_row."id" and y."invitation_id" = v_invitation."id" for update;
    if found then
      delete from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id";
      update "better_supabase"."rfq_quotes" y set "status" = 'submitted', "total_amount" = 0,
        "lead_time_days" = (v_input ->> 'leadTimeDays')::integer, "valid_until" = (v_input ->> 'validUntil')::date,
        "notes" = nullif(trim(v_input ->> 'notes'), ''), "revision" = y."revision" + 1,
        "submitted_by" = auth.uid(), "submitted_at" = now(), "updated_at" = now()
      where y."id" = v_quote."id" returning * into v_quote;
    else
      insert into "better_supabase"."rfq_quotes" ("tenant_id", "rfq_id", "invitation_id", "total_amount", "lead_time_days", "valid_until", "notes", "submitted_by")
      values (v_row."tenant_id", v_row."id", v_invitation."id", 0, (v_input ->> 'leadTimeDays')::integer,
        (v_input ->> 'validUntil')::date, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
      returning * into v_quote;
    end if;
    insert into "better_supabase"."rfq_quote_lines" ("tenant_id", "quote_id", "line_id", "unit_amount", "lead_time_days")
    select v_row."tenant_id", v_quote."id", (e ->> 'lineId')::uuid, (e ->> 'unitAmount')::bigint, (e ->> 'leadTimeDays')::integer
    from jsonb_array_elements(record_rfq_quote.lines) e;
    update "better_supabase"."rfq_quotes" y set "total_amount" = coalesce((
      select round(sum(z."unit_amount" * ln."quantity"))::bigint
      from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_lines" ln on ln."id" = z."line_id" where z."quote_id" = y."id"
    ), 0)
    where y."id" = v_quote."id" returning * into v_quote;
  exception when check_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    raise exception 'a quote needs a leadTimeDays of zero or more, a valid validUntil, notes of up to 4000 and unit amounts in minor units' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  update "better_supabase"."rfq_suppliers" y set "status" = 'quoted', "responded_at" = now() where y."id" = v_invitation."id";
  perform "better_supabase".emit_event(
    'rfq_quote.submitted',
    jsonb_build_object('organizationId', v_quote."tenant_id", 'id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'total', v_quote."total_amount"::text),
    'rfqs/' || v_quote."rfq_id"::text,
    (v_quote."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  perform better_supabase.audit_event(
    event_type => 'rfq_quote.submitted',
    category => 'data',
    target_type => 'rfq',
    record_id => v_quote."rfq_id"::text,
    target_label => v_row."number",
    summary => 'quote recorded',
    tenant => (v_quote."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_quote."tenant_id", 'id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'total', v_quote."total_amount"::text)
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_quote_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_quote."id";
    end if;
  end;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at") || jsonb_build_object('lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a submitted quote of an open request; the supplier can quote
-- again. Needs rfqs.write.
create or replace function "better_supabase"."withdraw_rfq_quote"(quote_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_quote "better_supabase"."rfq_quotes";
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = withdraw_rfq_quote.quote_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to withdraw quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id";
  if v_row."status" <> 'open' or v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote of an open request can be withdrawn' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = 'withdrawn', "updated_at" = now()
  where y."id" = v_quote."id" returning * into v_quote;
  update "better_supabase"."rfq_suppliers" y set "status" = 'invited' where y."id" = v_quote."invitation_id";
  perform "better_supabase".emit_event(
    'rfq_quote.withdrawn',
    jsonb_build_object('organizationId', v_quote."tenant_id", 'id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'total', v_quote."total_amount"::text),
    'rfqs/' || v_quote."rfq_id"::text,
    (v_quote."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  perform better_supabase.audit_event(
    event_type => 'rfq_quote.withdrawn',
    category => 'data',
    target_type => 'rfq',
    record_id => v_quote."rfq_id"::text,
    target_label => v_row."number",
    summary => 'quote withdrawn',
    tenant => (v_quote."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_quote."tenant_id", 'id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'total', v_quote."total_amount"::text)
  );
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at");
end;
$$;
revoke execute on function "better_supabase"."withdraw_rfq_quote"(uuid) from public, anon;
grant execute on function "better_supabase"."withdraw_rfq_quote"(uuid) to authenticated, service_role;

-- The quotes side by side. lines has one entry per requested line with every
-- live quote's unit price and line total (lowest marks the best price); quotes
-- has one entry per live quote with its total, whether it prices every line
-- (complete) and whether it is the lowest complete total. Amounts are minor
-- units as text.
create or replace function "better_supabase"."compare_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = compare_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'currency', v_row."currency", 'rfqId', v_row."id",
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'lineId', ln."id", 'ordinal', ln."ordinal", 'description', ln."description", 'quantity', ln."quantity",
        'offers', coalesce((
          select jsonb_agg(jsonb_build_object(
            'quoteId', y."id", 'invitationId', y."invitation_id", 'unitAmount', z."unit_amount"::text,
            'lineTotal', round(z."unit_amount" * ln."quantity")::bigint::text,
            'leadTimeDays', coalesce(z."lead_time_days", y."lead_time_days"),
            'lowest', z."unit_amount" = (
              select min(z2."unit_amount") from "better_supabase"."rfq_quote_lines" z2 join "better_supabase"."rfq_quotes" y2 on y2."id" = z2."quote_id"
              where z2."line_id" = ln."id" and y2."status" in ('submitted', 'awarded')
            )
          ) order by z."unit_amount", y."submitted_at", y."id")
          from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_quotes" y on y."id" = z."quote_id"
          where z."line_id" = ln."id" and y."status" in ('submitted', 'awarded')
        ), '[]'::jsonb)
      ) order by ln."ordinal")
      from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id"
    ), '[]'::jsonb),
    'quotes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'quoteId', c.id, 'invitationId', c.invitation_id, 'supplierType', c.supplier_type, 'supplierId', c.supplier_id,
        'status', c.status, 'total', c.total::text, 'leadTimeDays', c.lead_time_days, 'validUntil', c.valid_until,
        'complete', c.complete,
        'lowest', c.complete and c.total = c.best
      ) order by c.total, c.submitted_at, c.id)
      from (
        select d.*, min(d.total) filter (where d.complete) over () as best
        from (
        select y."id" as id, y."invitation_id" as invitation_id, i."supplier_type" as supplier_type,
          i."supplier_id" as supplier_id, y."status" as status, y."total_amount" as total,
          y."lead_time_days" as lead_time_days, y."valid_until" as valid_until, y."submitted_at" as submitted_at,
          (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id")
            = (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") as complete
        from "better_supabase"."rfq_quotes" y join "better_supabase"."rfq_suppliers" i on i."id" = y."invitation_id"
        where y."rfq_id" = v_row."id" and y."status" in ('submitted', 'awarded')
        ) d
      ) c
    ), '[]'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."compare_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."compare_rfq"(uuid) to authenticated, service_role;

-- Awards a closed or open request to one complete quote: the quote becomes
-- awarded, the other live quotes rejected and the request awarded. With a
-- location (and the inventory block) a draft purchase order for the quote's
-- supplier and prices is created and its id kept on the request; every line
-- then needs a variantId. Needs rfqs.manage and, for the purchase order, the
-- inventory purchase permission.
-- @bsb-human-only
create or replace function "better_supabase"."award_rfq"(rfq_id uuid, quote_id uuid, location uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_quote "better_supabase"."rfq_quotes";
  v_invitation "better_supabase"."rfq_suppliers";
  v_order uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = award_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to award requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('open', 'closed') then
    raise exception 'only an open or closed request can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = award_rfq.quote_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id")
    <> (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") then
    raise exception 'only a quote that prices every line can be awarded' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_award"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using award_rfq.rfq_id, award_rfq.quote_id;
    end if;
  end;
  select * into v_invitation from "better_supabase"."rfq_suppliers" i where i."id" = v_quote."invitation_id";
  if award_rfq.location is not null then
    if exists (select 1 from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id" and y."variant_id" is null) then
      raise exception 'every line needs a variantId to create a purchase order' using errcode = '22023', hint = 'RFQ_INVALID';
    end if;
    v_order := ("better_supabase"."upsert_purchase_order"(
      v_row."tenant_id", null, award_rfq.location, v_invitation."supplier_type", v_invitation."supplier_id",
      v_row."currency",
      case when v_quote."lead_time_days" is null then null else now() + make_interval(days => v_quote."lead_time_days") end,
      (select jsonb_agg(jsonb_build_object('variantId', y."variant_id", 'quantity', y."quantity", 'unitCost', z."unit_amount"::text) order by y."ordinal")
        from "better_supabase"."rfq_lines" y join "better_supabase"."rfq_quote_lines" z on z."line_id" = y."id" and z."quote_id" = v_quote."id"
        where y."rfq_id" = v_row."id"),
      v_row."number"
    ) ->> 'id')::uuid;
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = case when y."id" = v_quote."id" then 'awarded' else 'rejected' end, "updated_at" = now()
  where y."rfq_id" = v_row."id" and y."status" = 'submitted';
  update "better_supabase"."rfqs" x set "status" = 'awarded', "awarded_quote_id" = v_quote."id", "purchase_order_id" = v_order,
    "awarded_at" = now(), "closed_at" = coalesce(x."closed_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;

  if v_order is not null then
    perform "better_supabase"."record_document_flow"(v_row."tenant_id", 'rfq', v_row."id"::text, 'purchase_order', v_order::text, null, 'lineage', null);
  end if;
  perform "better_supabase".emit_event(
    'rfq.awarded',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id"),
    'rfqs/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  perform better_supabase.audit_event(
    event_type => 'rfq.awarded',
    category => 'data',
    target_type => 'rfq',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'request for quotation awarded',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'number', v_row."number", 'status', v_row."status", 'quoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_award"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) to authenticated, service_role;

-- The rfq status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'draft>open' then 'open'
        when 'open>closed' then 'close'
        when 'open>awarded' then 'award'
        when 'closed>awarded' then 'award'
        when 'draft>cancelled' then 'cancel'
        when 'open>cancelled' then 'cancel'
        when 'closed>cancelled' then 'cancel'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award') or (v_move is null and v_to in ('awarded')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('open', 'close', 'award', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_status"() from public, anon, authenticated;
create trigger "bsb_rfq_status_guard" after update on "better_supabase"."rfqs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_status"();
create trigger "bsb_rfq_status_insert_guard" after insert on "better_supabase"."rfqs"
for each row when (new."status"::text in ('awarded'))
execute function "better_supabase"."guard_rfq_status"();
-- Records each rfq status change. An import records none.
create or replace function "better_supabase"."record_rfq_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'rfq.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'rfq',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'draft>open' then 'open'
        when 'open>closed' then 'close'
        when 'open>awarded' then 'award'
        when 'closed>awarded' then 'award'
        when 'draft>cancelled' then 'cancel'
        when 'open>cancelled' then 'cancel'
        when 'closed>cancelled' then 'cancel'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'rfqs/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'rfq', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_rfq_status"() from public, anon, authenticated;
create trigger "bsb_rfq_status_record" after update on "better_supabase"."rfqs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_rfq_status"();

-- The rfq_quote status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_quote_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'withdrawn>submitted' then 'resubmit'
        when 'submitted>withdrawn' then 'withdraw'
        when 'submitted>awarded' then 'award'
        when 'submitted>rejected' then 'reject'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award', 'reject') or (v_move is null and v_to in ('awarded', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq quote can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('award', 'reject') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_quote_status"() from public, anon, authenticated;
create trigger "bsb_rfq_quote_status_guard" after update on "better_supabase"."rfq_quotes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_quote_status"();
create trigger "bsb_rfq_quote_status_insert_guard" after insert on "better_supabase"."rfq_quotes"
for each row when (new."status"::text in ('awarded', 'rejected'))
execute function "better_supabase"."guard_rfq_quote_status"();
-- Records each rfq_quote status change. An import records none.
create or replace function "better_supabase"."record_rfq_quote_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'rfq_quote.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'rfq_quote',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'withdrawn>submitted' then 'resubmit'
        when 'submitted>withdrawn' then 'withdraw'
        when 'submitted>awarded' then 'award'
        when 'submitted>rejected' then 'reject'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'rfq-quotes/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'rfq_quote', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_rfq_quote_status"() from public, anon, authenticated;
create trigger "bsb_rfq_quote_status_record" after update on "better_supabase"."rfq_quotes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_rfq_quote_status"();

-- The rfq_supplier status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_supplier_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'invited>quoted' then 'quote'
        when 'invited>declined' then 'decline'
        when 'quoted>invited' then 'withdraw'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq supplier can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_supplier_status"() from public, anon, authenticated;
create trigger "bsb_rfq_supplier_status_guard" after update on "better_supabase"."rfq_suppliers"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_supplier_status"();
-- Records each rfq_supplier status change. An import records none.
create or replace function "better_supabase"."record_rfq_supplier_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'rfq_supplier.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'rfq_supplier',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'invited>quoted' then 'quote'
        when 'invited>declined' then 'decline'
        when 'quoted>invited' then 'withdraw'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'rfq-suppliers/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/rfqs'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'rfq_supplier', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_rfq_supplier_status"() from public, anon, authenticated;
create trigger "bsb_rfq_supplier_status_record" after update on "better_supabase"."rfq_suppliers"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_rfq_supplier_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rfqs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfqs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfqs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfqs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_suppliers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_suppliers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_suppliers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_suppliers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quotes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quotes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quotes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quotes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quote_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quote_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quote_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quote_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "rfq_lines_tenant_idx" on "better_supabase"."rfq_lines" ("tenant_id");
create index "rfq_suppliers_tenant_idx" on "better_supabase"."rfq_suppliers" ("tenant_id");
create index "rfq_quotes_tenant_idx" on "better_supabase"."rfq_quotes" ("tenant_id");
create index "rfq_quote_lines_tenant_idx" on "better_supabase"."rfq_quote_lines" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."rfqs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rfq_quotes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.rfqs deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"rfq","event_prefix":"rfq"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.rfq_lines deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"rfq_line","event_prefix":"rfq_line"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.rfq_suppliers deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"rfq_supplier","event_prefix":"rfq_supplier"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.rfq_quotes deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"rfq_quote","event_prefix":"rfq_quote"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.rfq_quote_lines deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"rfq_quote_line","event_prefix":"rfq_quote_line"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block-data rfqs
-- @bsb-hash sha256:4f060bda0baa0954c3319bfb338686aa96c7946ee6b9106908b1bba5bf406eaa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rfqs', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block rfqs@1 managed
-- @bsb-hash sha256:de54556fb8045978c7a963db648b4e1dbc567638f529328dceb5feb3868c310b
-- Requests for quotation to invited suppliers, their quotes per line, a side by side comparison and an award that marks the winner and can create the purchase order.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Requests for quotation: lines to price, invited suppliers, their quotes, a
-- comparison and an award that can create the purchase order.

-- A request for quotation sent to suppliers. The number is RFQ-1, RFQ-2 and so
-- on, or the numbering block's format. awarded_quote_id and purchase_order_id
-- are set when the request is awarded.
create table "app_private"."rfqs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_rfqs_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'draft' constraint bsb_rfqs_status_check check ("status" in ('draft', 'open', 'closed', 'awarded', 'cancelled')),
  "currency" text not null constraint bsb_rfqs_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "due_at" timestamptz,
  "notes" text constraint bsb_rfqs_notes_check check ("notes" is null or length("notes") <= 4000),
  "awarded_quote_id" uuid,
  "purchase_order_id" uuid,
  "cancel_reason" text constraint bsb_rfqs_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 500),
  "opened_at" timestamptz,
  "closed_at" timestamptz,
  "awarded_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "sequence")
);
create index "rfqs_list_idx" on "app_private"."rfqs" ("tenant_id", "sequence" desc, "id");
create index "rfqs_status_idx" on "app_private"."rfqs" ("tenant_id", "status");
alter table "app_private"."rfqs" enable row level security;
revoke all on "app_private"."rfqs" from public, anon, authenticated;
grant select on "app_private"."rfqs" to authenticated;
grant all on "app_private"."rfqs" to service_role;
create policy bsb_rfqs_read on "app_private"."rfqs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- What is requested: a description, optionally a product variant of the
-- inventory block (needed to award into a purchase order), and a quantity.
create table "app_private"."rfq_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "app_private"."rfqs" ("id") on delete cascade,
  "ordinal" integer not null constraint bsb_rfq_lines_ordinal_check check ("ordinal" > 0),
  "description" text not null constraint bsb_rfq_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "variant_id" uuid,
  "quantity" numeric not null constraint bsb_rfq_lines_quantity_check check ("quantity" > 0),
  "unit" text constraint bsb_rfq_lines_unit_check check ("unit" is null or length("unit") <= 40),
  unique ("rfq_id", "ordinal")
);
alter table "app_private"."rfq_lines" enable row level security;
revoke all on "app_private"."rfq_lines" from public, anon, authenticated;
grant select on "app_private"."rfq_lines" to authenticated;
grant all on "app_private"."rfq_lines" to service_role;
create policy bsb_rfq_lines_read on "app_private"."rfq_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier invited to quote. supplier_type and supplier_id name a contacts
-- party (or another config.recordTypes record without the contacts block).
create table "app_private"."rfq_suppliers" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "app_private"."rfqs" ("id") on delete cascade,
  "supplier_type" text not null constraint bsb_rfq_suppliers_supplier_type_check check (length("supplier_type") >= 1 and length("supplier_type") <= 100),
  "supplier_id" text not null constraint bsb_rfq_suppliers_supplier_id_check check (length("supplier_id") >= 1 and length("supplier_id") <= 200),
  "status" text not null default 'invited' constraint bsb_rfq_suppliers_status_check check ("status" in ('invited', 'declined', 'quoted')),
  "invited_at" timestamptz not null default now(),
  "responded_at" timestamptz,
  unique ("rfq_id", "supplier_type", "supplier_id")
);
alter table "app_private"."rfq_suppliers" enable row level security;
revoke all on "app_private"."rfq_suppliers" from public, anon, authenticated;
grant select on "app_private"."rfq_suppliers" to authenticated;
grant all on "app_private"."rfq_suppliers" to service_role;
create policy bsb_rfq_suppliers_read on "app_private"."rfq_suppliers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier's answer. One quote per invitation; recording again replaces its
-- prices and raises the revision. total_amount is minor units of the request's
-- currency.
create table "app_private"."rfq_quotes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "app_private"."rfqs" ("id") on delete cascade,
  "invitation_id" uuid not null references "app_private"."rfq_suppliers" ("id") on delete cascade,
  "status" text not null default 'submitted' constraint bsb_rfq_quotes_status_check check ("status" in ('submitted', 'withdrawn', 'awarded', 'rejected')),
  "total_amount" bigint not null constraint bsb_rfq_quotes_total_amount_check check ("total_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quotes_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  "valid_until" date,
  "notes" text constraint bsb_rfq_quotes_notes_check check ("notes" is null or length("notes") <= 4000),
  "revision" integer not null default 1,
  "submitted_by" uuid,
  "submitted_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("rfq_id", "invitation_id")
);
create index "rfq_quotes_invitation_idx" on "app_private"."rfq_quotes" ("invitation_id");
alter table "app_private"."rfq_quotes" enable row level security;
revoke all on "app_private"."rfq_quotes" from public, anon, authenticated;
grant select on "app_private"."rfq_quotes" to authenticated;
grant all on "app_private"."rfq_quotes" to service_role;
create policy bsb_rfq_quotes_read on "app_private"."rfq_quotes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- The unit price of one requested line in a quote, in minor units. A quote
-- need not price every line, but only a complete quote can be awarded.
create table "app_private"."rfq_quote_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "quote_id" uuid not null references "app_private"."rfq_quotes" ("id") on delete cascade,
  "line_id" uuid not null references "app_private"."rfq_lines" ("id") on delete cascade,
  "unit_amount" bigint not null constraint bsb_rfq_quote_lines_unit_amount_check check ("unit_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quote_lines_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  unique ("quote_id", "line_id")
);
create index "rfq_quote_lines_line_idx" on "app_private"."rfq_quote_lines" ("line_id");
alter table "app_private"."rfq_quote_lines" enable row level security;
revoke all on "app_private"."rfq_quote_lines" from public, anon, authenticated;
grant select on "app_private"."rfq_quote_lines" to authenticated;
grant all on "app_private"."rfq_quote_lines" to service_role;
create policy bsb_rfq_quote_lines_read on "app_private"."rfq_quote_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));


-- Creates a draft request for quotation and numbers it (RFQ-1, or the
-- numbering block's format for rfq). input is { title, currency, dueAt, notes };
-- currency is an ISO 4217 code. lines is [{ description, variantId, quantity,
-- unit }]; a variantId (inventory) is only needed to award into a purchase
-- order. Needs rfqs.write.
create or replace function "app_private"."create_rfq"(tenant uuid, input jsonb, lines jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
  v_seq bigint;
  v_number text;
  v_input jsonb := coalesce(create_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_rfq.tenant is not null and coalesce(better_supabase.can('tenant', create_rfq.tenant, 'rfqs.write'), false))) then
    raise exception 'not allowed to create requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_create"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using create_rfq.tenant, create_rfq.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "app_private"."rfqs" x where x."tenant_id" = create_rfq.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "app_private"."rfqs" x where x."tenant_id" = create_rfq.tenant;
      v_number := 'RFQ-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "app_private"."rfqs" x where x."tenant_id" = create_rfq.tenant;
  v_number := 'RFQ-' || v_seq::text;
  end if;
  begin
    insert into "app_private"."rfqs" ("tenant_id", "number", "sequence", "title", "currency", "due_at", "notes", "created_by")
    values (create_rfq.tenant, v_number, v_seq, trim(v_input ->> 'title'), upper(trim(v_input ->> 'currency')),
      (v_input ->> 'dueAt')::timestamptz, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if jsonb_typeof(create_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(create_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'create_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "app_private"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select create_rfq.tenant, v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(create_rfq.lines) with ordinality as t(e, ord);
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "app_private"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "app_private"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "app_private"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "app_private"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "app_private"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."create_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."create_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Changes a draft: input is the same object as create_rfq (omitted keys stay),
-- lines replaces every line when given. Needs rfqs.write.
create or replace function "app_private"."update_rfq"(rfq_id uuid, input jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
  v_input jsonb := coalesce(update_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rfqs" x where x."id" = update_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can change' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    update "app_private"."rfqs" x set
      "title" = coalesce(trim(v_input ->> 'title'), x."title"),
      "currency" = coalesce(upper(trim(v_input ->> 'currency')), x."currency"),
      "due_at" = case when v_input ? 'dueAt' then (v_input ->> 'dueAt')::timestamptz else x."due_at" end,
      "notes" = case when v_input ? 'notes' then nullif(trim(v_input ->> 'notes'), '') else x."notes" end,
      "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if update_rfq.lines is not null then
    if jsonb_typeof(update_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(update_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'update_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
    delete from "app_private"."rfq_lines" y where y."rfq_id" = v_row."id";
    begin
      insert into "app_private"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select v_row."tenant_id", v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(update_rfq.lines) with ordinality as t(e, ord);
    exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
      raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
    end;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "app_private"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "app_private"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "app_private"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "app_private"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "app_private"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."update_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."update_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- One request with its lines, invited suppliers and quotes (each with its
-- prices).
create or replace function "app_private"."get_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
begin
  select * into v_row from "app_private"."rfqs" x where x."id" = get_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "app_private"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "app_private"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "app_private"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "app_private"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "app_private"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."get_rfq"(uuid) from public, anon;
grant execute on function "app_private"."get_rfq"(uuid) to authenticated, service_role;

-- Requests, newest first. filters is { status (a value or a list of them), sort,
-- direction, facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "app_private"."list_rfqs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rfqs.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_rfqs.tenant is not null and coalesce(better_supabase.can('tenant', list_rfqs.tenant, 'rfqs.read'), false))) then
    raise exception 'not allowed to read requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'RFQ_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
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
      select 1 from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'dueAt') then
    raise exception 'sort is one of number, dueAt' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_rfqs"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_rfqs"(uuid, jsonb) to authenticated, service_role;

-- Invites a supplier to quote on a draft or open request. With the contacts
-- block the supplier must be a company or person that holds the supplier role
-- and is not blocked. Needs rfqs.write.
create or replace function "app_private"."invite_rfq_supplier"(rfq_id uuid, supplier_type text, supplier_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
  v_invitation "app_private"."rfq_suppliers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rfqs" x where x."id" = invite_rfq_supplier.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to invite suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'open') then
    raise exception 'suppliers can only be invited while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(invite_rfq_supplier.supplier_type), '') = '' or coalesce(trim(invite_rfq_supplier.supplier_id), '') = '' then
    raise exception 'a supplier needs a type and an id' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "app_private"."rfq_suppliers" ("tenant_id", "rfq_id", "supplier_type", "supplier_id")
    values (v_row."tenant_id", v_row."id", trim(invite_rfq_supplier.supplier_type), trim(invite_rfq_supplier.supplier_id))
    returning * into v_invitation;
  exception when unique_violation then
    raise exception 'this supplier is already invited' using errcode = '22023', hint = 'RFQ_INVALID';
  when check_violation then
    raise exception 'a supplier needs a type of up to 100 and an id of up to 200 characters' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "app_private"."invite_rfq_supplier"(uuid, text, text) from public, anon;
grant execute on function "app_private"."invite_rfq_supplier"(uuid, text, text) to authenticated, service_role;

-- Records that an invited supplier will not quote. Needs rfqs.write.
create or replace function "app_private"."decline_rfq_supplier"(invitation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_invitation "app_private"."rfq_suppliers";
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_invitation from "app_private"."rfq_suppliers" x where x."id" = decline_rfq_supplier.invitation_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change invited suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select r."status" into v_status from "app_private"."rfqs" r where r."id" = v_invitation."rfq_id";
  if v_status not in ('draft', 'open') then
    raise exception 'a supplier can only decline while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if v_invitation."status" <> 'invited' then
    raise exception 'only a supplier that has not quoted can decline' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "app_private"."rfq_suppliers" x set "status" = 'declined', "responded_at" = now()
  where x."id" = v_invitation."id" returning * into v_invitation;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "app_private"."decline_rfq_supplier"(uuid) from public, anon;
grant execute on function "app_private"."decline_rfq_supplier"(uuid) to authenticated, service_role;

-- Opens a draft for quotes. It needs at least one line and one invited
-- supplier. Needs rfqs.write.
create or replace function "app_private"."open_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rfqs" x where x."id" = open_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to open requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can be opened' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if not exists (select 1 from "app_private"."rfq_lines" y where y."rfq_id" = v_row."id")
    or not exists (select 1 from "app_private"."rfq_suppliers" y where y."rfq_id" = v_row."id") then
    raise exception 'a request needs a line and an invited supplier before it opens' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "app_private"."rfqs" x set "status" = 'open', "opened_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."open_rfq"(uuid) from public, anon;
grant execute on function "app_private"."open_rfq"(uuid) to authenticated, service_role;

-- Stops taking quotes on an open request so the quotes can be compared and
-- one awarded. Needs rfqs.write.
create or replace function "app_private"."close_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rfqs" x where x."id" = close_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to close requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'only an open request can be closed' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "app_private"."rfqs" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."close_rfq"(uuid) from public, anon;
grant execute on function "app_private"."close_rfq"(uuid) to authenticated, service_role;

-- Cancels a request that is not awarded and says why. Needs rfqs.manage.
create or replace function "app_private"."cancel_rfq"(rfq_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rfqs" x where x."id" = cancel_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to cancel requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" in ('awarded', 'cancelled') then
    raise exception 'an awarded or cancelled request cannot be cancelled' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(cancel_rfq.reason), '') = '' or length(cancel_rfq.reason) > 500 then
    raise exception 'a reason of 1 to 500 characters is required' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "app_private"."rfqs" x set "status" = 'cancelled', "cancel_reason" = trim(cancel_rfq.reason), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."cancel_rfq"(uuid, text) from public, anon;
grant execute on function "app_private"."cancel_rfq"(uuid, text) to authenticated, service_role;


-- Records a supplier's quote, or replaces its earlier one (the revision goes
-- up). input is { leadTimeDays, validUntil, notes }; lines is [{ lineId,
-- unitAmount, leadTimeDays }] with unitAmount in minor units of the request's
-- currency. The request must be open and the supplier invited. The total is
-- the sum of unit amount times quantity. Needs rfqs.write.
create or replace function "app_private"."record_rfq_quote"(rfq_id uuid, invitation_id uuid, input jsonb, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
  v_invitation "app_private"."rfq_suppliers";
  v_quote "app_private"."rfq_quotes";
  v_input jsonb := coalesce(record_rfq_quote.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rfqs" x where x."id" = record_rfq_quote.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to record quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'quotes can only be recorded on an open request' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_invitation from "app_private"."rfq_suppliers" y
  where y."id" = record_rfq_quote.invitation_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if v_invitation."status" = 'declined' then
    raise exception 'this supplier declined to quote' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if jsonb_typeof(record_rfq_quote.lines) is distinct from 'array' or jsonb_array_length(record_rfq_quote.lines) = 0
    or exists (
      select 1 from jsonb_array_elements(record_rfq_quote.lines) e
      where jsonb_typeof(e) is distinct from 'object'
        or coalesce(e ->> 'lineId', '') !~ '^[0-9a-fA-F-]{36}$'
        or coalesce(e ->> 'unitAmount', '') !~ '^[0-9]{1,18}$'
    )
    or (select count(distinct e ->> 'lineId') from jsonb_array_elements(record_rfq_quote.lines) e) <> jsonb_array_length(record_rfq_quote.lines) then
    raise exception 'lines must be a non-empty list with a unique lineId and a unitAmount in minor units each' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_rfq_quote.lines) e
    where not exists (select 1 from "app_private"."rfq_lines" y where y."id" = (e ->> 'lineId')::uuid and y."rfq_id" = v_row."id")
  ) then
    raise exception 'a lineId is not a line of this request' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_quote_record"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using record_rfq_quote.rfq_id, record_rfq_quote.input;
    end if;
  end;
  begin
    select * into v_quote from "app_private"."rfq_quotes" y
    where y."rfq_id" = v_row."id" and y."invitation_id" = v_invitation."id" for update;
    if found then
      delete from "app_private"."rfq_quote_lines" z where z."quote_id" = v_quote."id";
      update "app_private"."rfq_quotes" y set "status" = 'submitted', "total_amount" = 0,
        "lead_time_days" = (v_input ->> 'leadTimeDays')::integer, "valid_until" = (v_input ->> 'validUntil')::date,
        "notes" = nullif(trim(v_input ->> 'notes'), ''), "revision" = y."revision" + 1,
        "submitted_by" = auth.uid(), "submitted_at" = now(), "updated_at" = now()
      where y."id" = v_quote."id" returning * into v_quote;
    else
      insert into "app_private"."rfq_quotes" ("tenant_id", "rfq_id", "invitation_id", "total_amount", "lead_time_days", "valid_until", "notes", "submitted_by")
      values (v_row."tenant_id", v_row."id", v_invitation."id", 0, (v_input ->> 'leadTimeDays')::integer,
        (v_input ->> 'validUntil')::date, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
      returning * into v_quote;
    end if;
    insert into "app_private"."rfq_quote_lines" ("tenant_id", "quote_id", "line_id", "unit_amount", "lead_time_days")
    select v_row."tenant_id", v_quote."id", (e ->> 'lineId')::uuid, (e ->> 'unitAmount')::bigint, (e ->> 'leadTimeDays')::integer
    from jsonb_array_elements(record_rfq_quote.lines) e;
    update "app_private"."rfq_quotes" y set "total_amount" = coalesce((
      select round(sum(z."unit_amount" * ln."quantity"))::bigint
      from "app_private"."rfq_quote_lines" z join "app_private"."rfq_lines" ln on ln."id" = z."line_id" where z."quote_id" = y."id"
    ), 0)
    where y."id" = v_quote."id" returning * into v_quote;
  exception when check_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    raise exception 'a quote needs a leadTimeDays of zero or more, a valid validUntil, notes of up to 4000 and unit amounts in minor units' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  update "app_private"."rfq_suppliers" y set "status" = 'quoted', "responded_at" = now() where y."id" = v_invitation."id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_quote_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_quote."id";
    end if;
  end;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "app_private"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at") || jsonb_build_object('lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "app_private"."rfq_quote_lines" z where z."quote_id" = v_quote."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a submitted quote of an open request; the supplier can quote
-- again. Needs rfqs.write.
create or replace function "app_private"."withdraw_rfq_quote"(quote_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_quote "app_private"."rfq_quotes";
  v_row "app_private"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_quote from "app_private"."rfq_quotes" y where y."id" = withdraw_rfq_quote.quote_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to withdraw quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."rfqs" x where x."id" = v_quote."rfq_id";
  if v_row."status" <> 'open' or v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote of an open request can be withdrawn' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "app_private"."rfq_quotes" y set "status" = 'withdrawn', "updated_at" = now()
  where y."id" = v_quote."id" returning * into v_quote;
  update "app_private"."rfq_suppliers" y set "status" = 'invited' where y."id" = v_quote."invitation_id";
  null;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "app_private"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at");
end;
$$;
revoke execute on function "app_private"."withdraw_rfq_quote"(uuid) from public, anon;
grant execute on function "app_private"."withdraw_rfq_quote"(uuid) to authenticated, service_role;

-- The quotes side by side. lines has one entry per requested line with every
-- live quote's unit price and line total (lowest marks the best price); quotes
-- has one entry per live quote with its total, whether it prices every line
-- (complete) and whether it is the lowest complete total. Amounts are minor
-- units as text.
create or replace function "app_private"."compare_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
begin
  select * into v_row from "app_private"."rfqs" x where x."id" = compare_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'currency', v_row."currency", 'rfqId', v_row."id",
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'lineId', ln."id", 'ordinal', ln."ordinal", 'description', ln."description", 'quantity', ln."quantity",
        'offers', coalesce((
          select jsonb_agg(jsonb_build_object(
            'quoteId', y."id", 'invitationId', y."invitation_id", 'unitAmount', z."unit_amount"::text,
            'lineTotal', round(z."unit_amount" * ln."quantity")::bigint::text,
            'leadTimeDays', coalesce(z."lead_time_days", y."lead_time_days"),
            'lowest', z."unit_amount" = (
              select min(z2."unit_amount") from "app_private"."rfq_quote_lines" z2 join "app_private"."rfq_quotes" y2 on y2."id" = z2."quote_id"
              where z2."line_id" = ln."id" and y2."status" in ('submitted', 'awarded')
            )
          ) order by z."unit_amount", y."submitted_at", y."id")
          from "app_private"."rfq_quote_lines" z join "app_private"."rfq_quotes" y on y."id" = z."quote_id"
          where z."line_id" = ln."id" and y."status" in ('submitted', 'awarded')
        ), '[]'::jsonb)
      ) order by ln."ordinal")
      from "app_private"."rfq_lines" ln where ln."rfq_id" = v_row."id"
    ), '[]'::jsonb),
    'quotes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'quoteId', c.id, 'invitationId', c.invitation_id, 'supplierType', c.supplier_type, 'supplierId', c.supplier_id,
        'status', c.status, 'total', c.total::text, 'leadTimeDays', c.lead_time_days, 'validUntil', c.valid_until,
        'complete', c.complete,
        'lowest', c.complete and c.total = c.best
      ) order by c.total, c.submitted_at, c.id)
      from (
        select d.*, min(d.total) filter (where d.complete) over () as best
        from (
        select y."id" as id, y."invitation_id" as invitation_id, i."supplier_type" as supplier_type,
          i."supplier_id" as supplier_id, y."status" as status, y."total_amount" as total,
          y."lead_time_days" as lead_time_days, y."valid_until" as valid_until, y."submitted_at" as submitted_at,
          (select count(*) from "app_private"."rfq_quote_lines" z where z."quote_id" = y."id")
            = (select count(*) from "app_private"."rfq_lines" ln where ln."rfq_id" = v_row."id") as complete
        from "app_private"."rfq_quotes" y join "app_private"."rfq_suppliers" i on i."id" = y."invitation_id"
        where y."rfq_id" = v_row."id" and y."status" in ('submitted', 'awarded')
        ) d
      ) c
    ), '[]'::jsonb)
  );
end;
$$;
revoke execute on function "app_private"."compare_rfq"(uuid) from public, anon;
grant execute on function "app_private"."compare_rfq"(uuid) to authenticated, service_role;

-- Awards a closed or open request to one complete quote: the quote becomes
-- awarded, the other live quotes rejected and the request awarded. With a
-- location (and the inventory block) a draft purchase order for the quote's
-- supplier and prices is created and its id kept on the request; every line
-- then needs a variantId. Needs rfqs.manage and, for the purchase order, the
-- inventory purchase permission.
-- @bsb-human-only
create or replace function "app_private"."award_rfq"(rfq_id uuid, quote_id uuid, location uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."rfqs";
  v_quote "app_private"."rfq_quotes";
  v_invitation "app_private"."rfq_suppliers";
  v_order uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rfqs" x where x."id" = award_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to award requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('open', 'closed') then
    raise exception 'only an open or closed request can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_quote from "app_private"."rfq_quotes" y where y."id" = award_rfq.quote_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if (select count(*) from "app_private"."rfq_quote_lines" z where z."quote_id" = v_quote."id")
    <> (select count(*) from "app_private"."rfq_lines" ln where ln."rfq_id" = v_row."id") then
    raise exception 'only a quote that prices every line can be awarded' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_award"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using award_rfq.rfq_id, award_rfq.quote_id;
    end if;
  end;
  select * into v_invitation from "app_private"."rfq_suppliers" i where i."id" = v_quote."invitation_id";
  if award_rfq.location is not null then
    raise exception 'a location needs the purchase order functions of the inventory block to create a purchase order' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "app_private"."rfq_quotes" y set "status" = case when y."id" = v_quote."id" then 'awarded' else 'rejected' end, "updated_at" = now()
  where y."rfq_id" = v_row."id" and y."status" = 'submitted';
  update "app_private"."rfqs" x set "status" = 'awarded', "awarded_quote_id" = v_quote."id", "purchase_order_id" = v_order,
    "awarded_at" = now(), "closed_at" = coalesce(x."closed_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;

  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_award"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."award_rfq"(uuid, uuid, uuid) from public, anon;
grant execute on function "app_private"."award_rfq"(uuid, uuid, uuid) to authenticated, service_role;

-- The rfq status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_rfq_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'draft>open' then 'open'
        when 'open>closed' then 'close'
        when 'open>awarded' then 'award'
        when 'closed>awarded' then 'award'
        when 'draft>cancelled' then 'cancel'
        when 'open>cancelled' then 'cancel'
        when 'closed>cancelled' then 'cancel'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award') or (v_move is null and v_to in ('awarded')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('open', 'close', 'award', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_rfq_status"() from public, anon, authenticated;
create trigger "bsb_rfq_status_guard" after update on "app_private"."rfqs"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_rfq_status"();
create trigger "bsb_rfq_status_insert_guard" after insert on "app_private"."rfqs"
for each row when (new."status"::text in ('awarded'))
execute function "app_private"."guard_rfq_status"();

-- The rfq_quote status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_rfq_quote_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'withdrawn>submitted' then 'resubmit'
        when 'submitted>withdrawn' then 'withdraw'
        when 'submitted>awarded' then 'award'
        when 'submitted>rejected' then 'reject'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award', 'reject') or (v_move is null and v_to in ('awarded', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq quote can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('award', 'reject') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_rfq_quote_status"() from public, anon, authenticated;
create trigger "bsb_rfq_quote_status_guard" after update on "app_private"."rfq_quotes"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_rfq_quote_status"();
create trigger "bsb_rfq_quote_status_insert_guard" after insert on "app_private"."rfq_quotes"
for each row when (new."status"::text in ('awarded', 'rejected'))
execute function "app_private"."guard_rfq_quote_status"();

-- The rfq_supplier status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_rfq_supplier_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'invited>quoted' then 'quote'
        when 'invited>declined' then 'decline'
        when 'quoted>invited' then 'withdraw'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq supplier can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_rfq_supplier_status"() from public, anon, authenticated;
create trigger "bsb_rfq_supplier_status_guard" after update on "app_private"."rfq_suppliers"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_rfq_supplier_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."rfqs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rfqs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rfqs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rfqs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."rfq_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rfq_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rfq_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rfq_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."rfq_suppliers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rfq_suppliers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rfq_suppliers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rfq_suppliers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."rfq_quotes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rfq_quotes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rfq_quotes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rfq_quotes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."rfq_quote_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rfq_quote_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rfq_quote_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rfq_quote_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "rfq_lines_tenant_idx" on "app_private"."rfq_lines" ("tenant_id");
create index "rfq_suppliers_tenant_idx" on "app_private"."rfq_suppliers" ("tenant_id");
create index "rfq_quotes_tenant_idx" on "app_private"."rfq_quotes" ("tenant_id");
create index "rfq_quote_lines_tenant_idx" on "app_private"."rfq_quote_lines" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."rfqs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."rfq_quotes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block-data rfqs
-- @bsb-hash sha256:4f060bda0baa0954c3319bfb338686aa96c7946ee6b9106908b1bba5bf406eaa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rfqs', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block rfqs@1 managed
-- @bsb-hash sha256:96f959bf897d7ac52dbe283508e0533b26faa11e4e5106b05b331c34886e2ba6
-- Requests for quotation to invited suppliers, their quotes per line, a side by side comparison and an award that marks the winner and can create the purchase order.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Requests for quotation: lines to price, invited suppliers, their quotes, a
-- comparison and an award that can create the purchase order.

-- A request for quotation sent to suppliers. The number is RFQ-1, RFQ-2 and so
-- on, or the numbering block's format. awarded_quote_id and purchase_order_id
-- are set when the request is awarded.
create table "better_supabase"."rfqs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_rfqs_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'draft' constraint bsb_rfqs_status_check check ("status" in ('draft', 'open', 'closed', 'awarded', 'cancelled')),
  "currency" text not null constraint bsb_rfqs_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "due_at" timestamptz,
  "notes" text constraint bsb_rfqs_notes_check check ("notes" is null or length("notes") <= 4000),
  "awarded_quote_id" uuid,
  "purchase_order_id" uuid,
  "cancel_reason" text constraint bsb_rfqs_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 500),
  "opened_at" timestamptz,
  "closed_at" timestamptz,
  "awarded_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "sequence")
);
create index "rfqs_list_idx" on "better_supabase"."rfqs" ("tenant_id", "sequence" desc, "id");
create index "rfqs_status_idx" on "better_supabase"."rfqs" ("tenant_id", "status");
alter table "better_supabase"."rfqs" enable row level security;
revoke all on "better_supabase"."rfqs" from public, anon, authenticated;
grant select on "better_supabase"."rfqs" to authenticated;
grant all on "better_supabase"."rfqs" to service_role;
create policy bsb_rfqs_read on "better_supabase"."rfqs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- What is requested: a description, optionally a product variant of the
-- inventory block (needed to award into a purchase order), and a quantity.
create table "better_supabase"."rfq_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "ordinal" integer not null constraint bsb_rfq_lines_ordinal_check check ("ordinal" > 0),
  "description" text not null constraint bsb_rfq_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "variant_id" uuid,
  "quantity" numeric not null constraint bsb_rfq_lines_quantity_check check ("quantity" > 0),
  "unit" text constraint bsb_rfq_lines_unit_check check ("unit" is null or length("unit") <= 40),
  unique ("rfq_id", "ordinal")
);
alter table "better_supabase"."rfq_lines" enable row level security;
revoke all on "better_supabase"."rfq_lines" from public, anon, authenticated;
grant select on "better_supabase"."rfq_lines" to authenticated;
grant all on "better_supabase"."rfq_lines" to service_role;
create policy bsb_rfq_lines_read on "better_supabase"."rfq_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier invited to quote. supplier_type and supplier_id name a contacts
-- party (or another config.recordTypes record without the contacts block).
create table "better_supabase"."rfq_suppliers" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "supplier_type" text not null constraint bsb_rfq_suppliers_supplier_type_check check (length("supplier_type") >= 1 and length("supplier_type") <= 100),
  "supplier_id" text not null constraint bsb_rfq_suppliers_supplier_id_check check (length("supplier_id") >= 1 and length("supplier_id") <= 200),
  "status" text not null default 'invited' constraint bsb_rfq_suppliers_status_check check ("status" in ('invited', 'declined', 'quoted')),
  "invited_at" timestamptz not null default now(),
  "responded_at" timestamptz,
  unique ("rfq_id", "supplier_type", "supplier_id")
);
alter table "better_supabase"."rfq_suppliers" enable row level security;
revoke all on "better_supabase"."rfq_suppliers" from public, anon, authenticated;
grant select on "better_supabase"."rfq_suppliers" to authenticated;
grant all on "better_supabase"."rfq_suppliers" to service_role;
create policy bsb_rfq_suppliers_read on "better_supabase"."rfq_suppliers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier's answer. One quote per invitation; recording again replaces its
-- prices and raises the revision. total_amount is minor units of the request's
-- currency.
create table "better_supabase"."rfq_quotes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "invitation_id" uuid not null references "better_supabase"."rfq_suppliers" ("id") on delete cascade,
  "status" text not null default 'submitted' constraint bsb_rfq_quotes_status_check check ("status" in ('submitted', 'withdrawn', 'awarded', 'rejected')),
  "total_amount" bigint not null constraint bsb_rfq_quotes_total_amount_check check ("total_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quotes_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  "valid_until" date,
  "notes" text constraint bsb_rfq_quotes_notes_check check ("notes" is null or length("notes") <= 4000),
  "revision" integer not null default 1,
  "submitted_by" uuid,
  "submitted_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("rfq_id", "invitation_id")
);
create index "rfq_quotes_invitation_idx" on "better_supabase"."rfq_quotes" ("invitation_id");
alter table "better_supabase"."rfq_quotes" enable row level security;
revoke all on "better_supabase"."rfq_quotes" from public, anon, authenticated;
grant select on "better_supabase"."rfq_quotes" to authenticated;
grant all on "better_supabase"."rfq_quotes" to service_role;
create policy bsb_rfq_quotes_read on "better_supabase"."rfq_quotes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- The unit price of one requested line in a quote, in minor units. A quote
-- need not price every line, but only a complete quote can be awarded.
create table "better_supabase"."rfq_quote_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "quote_id" uuid not null references "better_supabase"."rfq_quotes" ("id") on delete cascade,
  "line_id" uuid not null references "better_supabase"."rfq_lines" ("id") on delete cascade,
  "unit_amount" bigint not null constraint bsb_rfq_quote_lines_unit_amount_check check ("unit_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quote_lines_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  unique ("quote_id", "line_id")
);
create index "rfq_quote_lines_line_idx" on "better_supabase"."rfq_quote_lines" ("line_id");
alter table "better_supabase"."rfq_quote_lines" enable row level security;
revoke all on "better_supabase"."rfq_quote_lines" from public, anon, authenticated;
grant select on "better_supabase"."rfq_quote_lines" to authenticated;
grant all on "better_supabase"."rfq_quote_lines" to service_role;
create policy bsb_rfq_quote_lines_read on "better_supabase"."rfq_quote_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));


-- Creates a draft request for quotation and numbers it (RFQ-1, or the
-- numbering block's format for rfq). input is { title, currency, dueAt, notes };
-- currency is an ISO 4217 code. lines is [{ description, variantId, quantity,
-- unit }]; a variantId (inventory) is only needed to award into a purchase
-- order. Needs rfqs.write.
create or replace function "better_supabase"."create_rfq"(tenant uuid, input jsonb, lines jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_seq bigint;
  v_number text;
  v_input jsonb := coalesce(create_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_rfq.tenant is not null and coalesce(better_supabase.can('tenant', create_rfq.tenant, 'rfqs.write'), false))) then
    raise exception 'not allowed to create requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_create"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using create_rfq.tenant, create_rfq.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant;
      v_number := 'RFQ-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant;
  v_number := 'RFQ-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."rfqs" ("tenant_id", "number", "sequence", "title", "currency", "due_at", "notes", "created_by")
    values (create_rfq.tenant, v_number, v_seq, trim(v_input ->> 'title'), upper(trim(v_input ->> 'currency')),
      (v_input ->> 'dueAt')::timestamptz, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if jsonb_typeof(create_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(create_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'create_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select create_rfq.tenant, v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(create_rfq.lines) with ordinality as t(e, ord);
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Changes a draft: input is the same object as create_rfq (omitted keys stay),
-- lines replaces every line when given. Needs rfqs.write.
create or replace function "better_supabase"."update_rfq"(rfq_id uuid, input jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_input jsonb := coalesce(update_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = update_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can change' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    update "better_supabase"."rfqs" x set
      "title" = coalesce(trim(v_input ->> 'title'), x."title"),
      "currency" = coalesce(upper(trim(v_input ->> 'currency')), x."currency"),
      "due_at" = case when v_input ? 'dueAt' then (v_input ->> 'dueAt')::timestamptz else x."due_at" end,
      "notes" = case when v_input ? 'notes' then nullif(trim(v_input ->> 'notes'), '') else x."notes" end,
      "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if update_rfq.lines is not null then
    if jsonb_typeof(update_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(update_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'update_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
    delete from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id";
    begin
      insert into "better_supabase"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select v_row."tenant_id", v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(update_rfq.lines) with ordinality as t(e, ord);
    exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
      raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
    end;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- One request with its lines, invited suppliers and quotes (each with its
-- prices).
create or replace function "better_supabase"."get_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = get_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rfq"(uuid) to authenticated, service_role;

-- Requests, newest first. filters is { status (a value or a list of them), sort,
-- direction, facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rfqs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rfqs.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_rfqs.tenant is not null and coalesce(better_supabase.can('tenant', list_rfqs.tenant, 'rfqs.read'), false))) then
    raise exception 'not allowed to read requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'RFQ_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'dueAt') then
    raise exception 'sort is one of number, dueAt' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rfqs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rfqs"(uuid, jsonb) to authenticated, service_role;

-- Invites a supplier to quote on a draft or open request. With the contacts
-- block the supplier must be a company or person that holds the supplier role
-- and is not blocked. Needs rfqs.write.
create or replace function "better_supabase"."invite_rfq_supplier"(rfq_id uuid, supplier_type text, supplier_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = invite_rfq_supplier.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to invite suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'open') then
    raise exception 'suppliers can only be invited while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(invite_rfq_supplier.supplier_type), '') = '' or coalesce(trim(invite_rfq_supplier.supplier_id), '') = '' then
    raise exception 'a supplier needs a type and an id' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_suppliers" ("tenant_id", "rfq_id", "supplier_type", "supplier_id")
    values (v_row."tenant_id", v_row."id", trim(invite_rfq_supplier.supplier_type), trim(invite_rfq_supplier.supplier_id))
    returning * into v_invitation;
  exception when unique_violation then
    raise exception 'this supplier is already invited' using errcode = '22023', hint = 'RFQ_INVALID';
  when check_violation then
    raise exception 'a supplier needs a type of up to 100 and an id of up to 200 characters' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) to authenticated, service_role;

-- Records that an invited supplier will not quote. Needs rfqs.write.
create or replace function "better_supabase"."decline_rfq_supplier"(invitation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_invitation "better_supabase"."rfq_suppliers";
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" x where x."id" = decline_rfq_supplier.invitation_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change invited suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select r."status" into v_status from "better_supabase"."rfqs" r where r."id" = v_invitation."rfq_id";
  if v_status not in ('draft', 'open') then
    raise exception 'a supplier can only decline while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if v_invitation."status" <> 'invited' then
    raise exception 'only a supplier that has not quoted can decline' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_suppliers" x set "status" = 'declined', "responded_at" = now()
  where x."id" = v_invitation."id" returning * into v_invitation;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."decline_rfq_supplier"(uuid) from public, anon;
grant execute on function "better_supabase"."decline_rfq_supplier"(uuid) to authenticated, service_role;

-- Opens a draft for quotes. It needs at least one line and one invited
-- supplier. Needs rfqs.write.
create or replace function "better_supabase"."open_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = open_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to open requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can be opened' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if not exists (select 1 from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id")
    or not exists (select 1 from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id") then
    raise exception 'a request needs a line and an invited supplier before it opens' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'open', "opened_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."open_rfq"(uuid) to authenticated, service_role;

-- Stops taking quotes on an open request so the quotes can be compared and
-- one awarded. Needs rfqs.write.
create or replace function "better_supabase"."close_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = close_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to close requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'only an open request can be closed' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."close_rfq"(uuid) to authenticated, service_role;

-- Cancels a request that is not awarded and says why. Needs rfqs.manage.
create or replace function "better_supabase"."cancel_rfq"(rfq_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = cancel_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to cancel requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" in ('awarded', 'cancelled') then
    raise exception 'an awarded or cancelled request cannot be cancelled' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(cancel_rfq.reason), '') = '' or length(cancel_rfq.reason) > 500 then
    raise exception 'a reason of 1 to 500 characters is required' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'cancelled', "cancel_reason" = trim(cancel_rfq.reason), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rfq"(uuid, text) from public, anon;
grant execute on function "better_supabase"."cancel_rfq"(uuid, text) to authenticated, service_role;


-- Records a supplier's quote, or replaces its earlier one (the revision goes
-- up). input is { leadTimeDays, validUntil, notes }; lines is [{ lineId,
-- unitAmount, leadTimeDays }] with unitAmount in minor units of the request's
-- currency. The request must be open and the supplier invited. The total is
-- the sum of unit amount times quantity. Needs rfqs.write.
create or replace function "better_supabase"."record_rfq_quote"(rfq_id uuid, invitation_id uuid, input jsonb, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
  v_quote "better_supabase"."rfq_quotes";
  v_input jsonb := coalesce(record_rfq_quote.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = record_rfq_quote.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to record quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'quotes can only be recorded on an open request' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" y
  where y."id" = record_rfq_quote.invitation_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if v_invitation."status" = 'declined' then
    raise exception 'this supplier declined to quote' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if jsonb_typeof(record_rfq_quote.lines) is distinct from 'array' or jsonb_array_length(record_rfq_quote.lines) = 0
    or exists (
      select 1 from jsonb_array_elements(record_rfq_quote.lines) e
      where jsonb_typeof(e) is distinct from 'object'
        or coalesce(e ->> 'lineId', '') !~ '^[0-9a-fA-F-]{36}$'
        or coalesce(e ->> 'unitAmount', '') !~ '^[0-9]{1,18}$'
    )
    or (select count(distinct e ->> 'lineId') from jsonb_array_elements(record_rfq_quote.lines) e) <> jsonb_array_length(record_rfq_quote.lines) then
    raise exception 'lines must be a non-empty list with a unique lineId and a unitAmount in minor units each' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_rfq_quote.lines) e
    where not exists (select 1 from "better_supabase"."rfq_lines" y where y."id" = (e ->> 'lineId')::uuid and y."rfq_id" = v_row."id")
  ) then
    raise exception 'a lineId is not a line of this request' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_quote_record"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using record_rfq_quote.rfq_id, record_rfq_quote.input;
    end if;
  end;
  begin
    select * into v_quote from "better_supabase"."rfq_quotes" y
    where y."rfq_id" = v_row."id" and y."invitation_id" = v_invitation."id" for update;
    if found then
      delete from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id";
      update "better_supabase"."rfq_quotes" y set "status" = 'submitted', "total_amount" = 0,
        "lead_time_days" = (v_input ->> 'leadTimeDays')::integer, "valid_until" = (v_input ->> 'validUntil')::date,
        "notes" = nullif(trim(v_input ->> 'notes'), ''), "revision" = y."revision" + 1,
        "submitted_by" = auth.uid(), "submitted_at" = now(), "updated_at" = now()
      where y."id" = v_quote."id" returning * into v_quote;
    else
      insert into "better_supabase"."rfq_quotes" ("tenant_id", "rfq_id", "invitation_id", "total_amount", "lead_time_days", "valid_until", "notes", "submitted_by")
      values (v_row."tenant_id", v_row."id", v_invitation."id", 0, (v_input ->> 'leadTimeDays')::integer,
        (v_input ->> 'validUntil')::date, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
      returning * into v_quote;
    end if;
    insert into "better_supabase"."rfq_quote_lines" ("tenant_id", "quote_id", "line_id", "unit_amount", "lead_time_days")
    select v_row."tenant_id", v_quote."id", (e ->> 'lineId')::uuid, (e ->> 'unitAmount')::bigint, (e ->> 'leadTimeDays')::integer
    from jsonb_array_elements(record_rfq_quote.lines) e;
    update "better_supabase"."rfq_quotes" y set "total_amount" = coalesce((
      select round(sum(z."unit_amount" * ln."quantity"))::bigint
      from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_lines" ln on ln."id" = z."line_id" where z."quote_id" = y."id"
    ), 0)
    where y."id" = v_quote."id" returning * into v_quote;
  exception when check_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    raise exception 'a quote needs a leadTimeDays of zero or more, a valid validUntil, notes of up to 4000 and unit amounts in minor units' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  update "better_supabase"."rfq_suppliers" y set "status" = 'quoted', "responded_at" = now() where y."id" = v_invitation."id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_quote_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_quote."id";
    end if;
  end;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at") || jsonb_build_object('lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a submitted quote of an open request; the supplier can quote
-- again. Needs rfqs.write.
create or replace function "better_supabase"."withdraw_rfq_quote"(quote_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_quote "better_supabase"."rfq_quotes";
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = withdraw_rfq_quote.quote_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to withdraw quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id";
  if v_row."status" <> 'open' or v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote of an open request can be withdrawn' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = 'withdrawn', "updated_at" = now()
  where y."id" = v_quote."id" returning * into v_quote;
  update "better_supabase"."rfq_suppliers" y set "status" = 'invited' where y."id" = v_quote."invitation_id";
  null;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at");
end;
$$;
revoke execute on function "better_supabase"."withdraw_rfq_quote"(uuid) from public, anon;
grant execute on function "better_supabase"."withdraw_rfq_quote"(uuid) to authenticated, service_role;

-- The quotes side by side. lines has one entry per requested line with every
-- live quote's unit price and line total (lowest marks the best price); quotes
-- has one entry per live quote with its total, whether it prices every line
-- (complete) and whether it is the lowest complete total. Amounts are minor
-- units as text.
create or replace function "better_supabase"."compare_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = compare_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'currency', v_row."currency", 'rfqId', v_row."id",
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'lineId', ln."id", 'ordinal', ln."ordinal", 'description', ln."description", 'quantity', ln."quantity",
        'offers', coalesce((
          select jsonb_agg(jsonb_build_object(
            'quoteId', y."id", 'invitationId', y."invitation_id", 'unitAmount', z."unit_amount"::text,
            'lineTotal', round(z."unit_amount" * ln."quantity")::bigint::text,
            'leadTimeDays', coalesce(z."lead_time_days", y."lead_time_days"),
            'lowest', z."unit_amount" = (
              select min(z2."unit_amount") from "better_supabase"."rfq_quote_lines" z2 join "better_supabase"."rfq_quotes" y2 on y2."id" = z2."quote_id"
              where z2."line_id" = ln."id" and y2."status" in ('submitted', 'awarded')
            )
          ) order by z."unit_amount", y."submitted_at", y."id")
          from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_quotes" y on y."id" = z."quote_id"
          where z."line_id" = ln."id" and y."status" in ('submitted', 'awarded')
        ), '[]'::jsonb)
      ) order by ln."ordinal")
      from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id"
    ), '[]'::jsonb),
    'quotes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'quoteId', c.id, 'invitationId', c.invitation_id, 'supplierType', c.supplier_type, 'supplierId', c.supplier_id,
        'status', c.status, 'total', c.total::text, 'leadTimeDays', c.lead_time_days, 'validUntil', c.valid_until,
        'complete', c.complete,
        'lowest', c.complete and c.total = c.best
      ) order by c.total, c.submitted_at, c.id)
      from (
        select d.*, min(d.total) filter (where d.complete) over () as best
        from (
        select y."id" as id, y."invitation_id" as invitation_id, i."supplier_type" as supplier_type,
          i."supplier_id" as supplier_id, y."status" as status, y."total_amount" as total,
          y."lead_time_days" as lead_time_days, y."valid_until" as valid_until, y."submitted_at" as submitted_at,
          (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id")
            = (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") as complete
        from "better_supabase"."rfq_quotes" y join "better_supabase"."rfq_suppliers" i on i."id" = y."invitation_id"
        where y."rfq_id" = v_row."id" and y."status" in ('submitted', 'awarded')
        ) d
      ) c
    ), '[]'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."compare_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."compare_rfq"(uuid) to authenticated, service_role;

-- Awards a closed or open request to one complete quote: the quote becomes
-- awarded, the other live quotes rejected and the request awarded. With a
-- location (and the inventory block) a draft purchase order for the quote's
-- supplier and prices is created and its id kept on the request; every line
-- then needs a variantId. Needs rfqs.manage and, for the purchase order, the
-- inventory purchase permission.
-- @bsb-human-only
create or replace function "better_supabase"."award_rfq"(rfq_id uuid, quote_id uuid, location uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_quote "better_supabase"."rfq_quotes";
  v_invitation "better_supabase"."rfq_suppliers";
  v_order uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = award_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to award requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('open', 'closed') then
    raise exception 'only an open or closed request can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = award_rfq.quote_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id")
    <> (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") then
    raise exception 'only a quote that prices every line can be awarded' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_award"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using award_rfq.rfq_id, award_rfq.quote_id;
    end if;
  end;
  select * into v_invitation from "better_supabase"."rfq_suppliers" i where i."id" = v_quote."invitation_id";
  if award_rfq.location is not null then
    raise exception 'a location needs the purchase order functions of the inventory block to create a purchase order' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = case when y."id" = v_quote."id" then 'awarded' else 'rejected' end, "updated_at" = now()
  where y."rfq_id" = v_row."id" and y."status" = 'submitted';
  update "better_supabase"."rfqs" x set "status" = 'awarded', "awarded_quote_id" = v_quote."id", "purchase_order_id" = v_order,
    "awarded_at" = now(), "closed_at" = coalesce(x."closed_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;

  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_award"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) to authenticated, service_role;

-- The rfq status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'draft>open' then 'open'
        when 'open>closed' then 'close'
        when 'open>awarded' then 'award'
        when 'closed>awarded' then 'award'
        when 'draft>cancelled' then 'cancel'
        when 'open>cancelled' then 'cancel'
        when 'closed>cancelled' then 'cancel'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award') or (v_move is null and v_to in ('awarded')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('open', 'close', 'award', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_status"() from public, anon, authenticated;
create trigger "bsb_rfq_status_guard" after update on "better_supabase"."rfqs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_status"();
create trigger "bsb_rfq_status_insert_guard" after insert on "better_supabase"."rfqs"
for each row when (new."status"::text in ('awarded'))
execute function "better_supabase"."guard_rfq_status"();

-- The rfq_quote status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_quote_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'withdrawn>submitted' then 'resubmit'
        when 'submitted>withdrawn' then 'withdraw'
        when 'submitted>awarded' then 'award'
        when 'submitted>rejected' then 'reject'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award', 'reject') or (v_move is null and v_to in ('awarded', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq quote can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('award', 'reject') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_quote_status"() from public, anon, authenticated;
create trigger "bsb_rfq_quote_status_guard" after update on "better_supabase"."rfq_quotes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_quote_status"();
create trigger "bsb_rfq_quote_status_insert_guard" after insert on "better_supabase"."rfq_quotes"
for each row when (new."status"::text in ('awarded', 'rejected'))
execute function "better_supabase"."guard_rfq_quote_status"();

-- The rfq_supplier status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_supplier_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'invited>quoted' then 'quote'
        when 'invited>declined' then 'decline'
        when 'quoted>invited' then 'withdraw'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq supplier can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_supplier_status"() from public, anon, authenticated;
create trigger "bsb_rfq_supplier_status_guard" after update on "better_supabase"."rfq_suppliers"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_supplier_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rfqs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfqs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfqs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfqs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_suppliers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_suppliers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_suppliers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_suppliers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quotes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quotes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quotes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quotes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quote_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quote_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quote_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quote_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "rfq_lines_tenant_idx" on "better_supabase"."rfq_lines" ("tenant_id");
create index "rfq_suppliers_tenant_idx" on "better_supabase"."rfq_suppliers" ("tenant_id");
create index "rfq_quotes_tenant_idx" on "better_supabase"."rfq_quotes" ("tenant_id");
create index "rfq_quote_lines_tenant_idx" on "better_supabase"."rfq_quote_lines" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."rfqs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rfq_quotes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.rfqs.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_rfq"(tenant uuid, input jsonb, lines jsonb default '[]')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_rfq"($1, $2, $3) $$;
revoke execute on function "api"."create_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."create_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."update_rfq"(rfq_id uuid, input jsonb, lines jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_rfq"($1, $2, $3) $$;
revoke execute on function "api"."update_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."update_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."get_rfq"(rfq_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_rfq"($1) $$;
revoke execute on function "api"."get_rfq"(uuid) from public, anon;
grant execute on function "api"."get_rfq"(uuid) to authenticated, service_role;

create or replace function "api"."list_rfqs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_rfqs"($1, $2) $$;
revoke execute on function "api"."list_rfqs"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_rfqs"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."invite_rfq_supplier"(rfq_id uuid, supplier_type text, supplier_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."invite_rfq_supplier"($1, $2, $3) $$;
revoke execute on function "api"."invite_rfq_supplier"(uuid, text, text) from public, anon;
grant execute on function "api"."invite_rfq_supplier"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."decline_rfq_supplier"(invitation_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."decline_rfq_supplier"($1) $$;
revoke execute on function "api"."decline_rfq_supplier"(uuid) from public, anon;
grant execute on function "api"."decline_rfq_supplier"(uuid) to authenticated, service_role;

create or replace function "api"."open_rfq"(rfq_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."open_rfq"($1) $$;
revoke execute on function "api"."open_rfq"(uuid) from public, anon;
grant execute on function "api"."open_rfq"(uuid) to authenticated, service_role;

create or replace function "api"."close_rfq"(rfq_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."close_rfq"($1) $$;
revoke execute on function "api"."close_rfq"(uuid) from public, anon;
grant execute on function "api"."close_rfq"(uuid) to authenticated, service_role;

create or replace function "api"."cancel_rfq"(rfq_id uuid, reason text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."cancel_rfq"($1, $2) $$;
revoke execute on function "api"."cancel_rfq"(uuid, text) from public, anon;
grant execute on function "api"."cancel_rfq"(uuid, text) to authenticated, service_role;

create or replace function "api"."record_rfq_quote"(rfq_id uuid, invitation_id uuid, input jsonb, lines jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_rfq_quote"($1, $2, $3, $4) $$;
revoke execute on function "api"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."withdraw_rfq_quote"(quote_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."withdraw_rfq_quote"($1) $$;
revoke execute on function "api"."withdraw_rfq_quote"(uuid) from public, anon;
grant execute on function "api"."withdraw_rfq_quote"(uuid) to authenticated, service_role;

create or replace function "api"."compare_rfq"(rfq_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."compare_rfq"($1) $$;
revoke execute on function "api"."compare_rfq"(uuid) from public, anon;
grant execute on function "api"."compare_rfq"(uuid) to authenticated, service_role;

create or replace function "api"."award_rfq"(rfq_id uuid, quote_id uuid, location uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."award_rfq"($1, $2, $3) $$;
revoke execute on function "api"."award_rfq"(uuid, uuid, uuid) from public, anon;
grant execute on function "api"."award_rfq"(uuid, uuid, uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block-data rfqs
-- @bsb-hash sha256:4f060bda0baa0954c3319bfb338686aa96c7946ee6b9106908b1bba5bf406eaa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rfqs', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block rfqs@1 managed
-- @bsb-hash sha256:7a2640deac58152022e7fc055f920178b3682d28756b1df8bd8b832ad2bcbf90
-- Requests for quotation to invited suppliers, their quotes per line, a side by side comparison and an award that marks the winner and can create the purchase order.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Requests for quotation: lines to price, invited suppliers, their quotes, a
-- comparison and an award that can create the purchase order.

-- A request for quotation sent to suppliers. The number is RFQ-1, RFQ-2 and so
-- on, or the numbering block's format. awarded_quote_id and purchase_order_id
-- are set when the request is awarded.
-- better_supabase.rfqs is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rfqs" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rfqs" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rfqs" add column if not exists "number" text;
alter table "better_supabase"."rfqs" add column if not exists "sequence" bigint;
alter table "better_supabase"."rfqs" add column if not exists "title" text constraint bsb_rfqs_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."rfqs" add column if not exists "status" text not null default 'draft' constraint bsb_rfqs_status_check check ("status" in ('draft', 'open', 'closed', 'awarded', 'cancelled'));
alter table "better_supabase"."rfqs" add column if not exists "currency" text constraint bsb_rfqs_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."rfqs" add column if not exists "due_at" timestamptz;
alter table "better_supabase"."rfqs" add column if not exists "notes" text constraint bsb_rfqs_notes_check check ("notes" is null or length("notes") <= 4000);
alter table "better_supabase"."rfqs" add column if not exists "awarded_quote_id" uuid;
alter table "better_supabase"."rfqs" add column if not exists "purchase_order_id" uuid;
alter table "better_supabase"."rfqs" add column if not exists "cancel_reason" text constraint bsb_rfqs_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 500);
alter table "better_supabase"."rfqs" add column if not exists "opened_at" timestamptz;
alter table "better_supabase"."rfqs" add column if not exists "closed_at" timestamptz;
alter table "better_supabase"."rfqs" add column if not exists "awarded_at" timestamptz;
alter table "better_supabase"."rfqs" add column if not exists "created_by" uuid;
alter table "better_supabase"."rfqs" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."rfqs" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "rfqs_id_idx" on "better_supabase"."rfqs" ("id");
create unique index if not exists "bsb_rfqs_tenant_id_key" on "better_supabase"."rfqs" ("tenant_id", "id");
create index if not exists "rfqs_list_idx" on "better_supabase"."rfqs" ("tenant_id", "sequence" desc, "id");
create index if not exists "rfqs_status_idx" on "better_supabase"."rfqs" ("tenant_id", "status");
alter table "better_supabase"."rfqs" enable row level security;
grant select on "better_supabase"."rfqs" to authenticated;
grant all on "better_supabase"."rfqs" to service_role;
create policy bsb_rfqs_read on "better_supabase"."rfqs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- What is requested: a description, optionally a product variant of the
-- inventory block (needed to award into a purchase order), and a quantity.
-- better_supabase.rfq_lines is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rfq_lines" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rfq_lines" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rfq_lines" add column if not exists "rfq_id" uuid;
alter table "better_supabase"."rfq_lines" add column if not exists "ordinal" integer constraint bsb_rfq_lines_ordinal_check check ("ordinal" > 0);
alter table "better_supabase"."rfq_lines" add column if not exists "description" text constraint bsb_rfq_lines_description_check check (length("description") >= 1 and length("description") <= 500);
alter table "better_supabase"."rfq_lines" add column if not exists "variant_id" uuid;
alter table "better_supabase"."rfq_lines" add column if not exists "quantity" numeric constraint bsb_rfq_lines_quantity_check check ("quantity" > 0);
alter table "better_supabase"."rfq_lines" add column if not exists "unit" text constraint bsb_rfq_lines_unit_check check ("unit" is null or length("unit") <= 40);
create index if not exists "rfq_lines_id_idx" on "better_supabase"."rfq_lines" ("id");
create unique index if not exists "bsb_rfq_lines_tenant_id_key" on "better_supabase"."rfq_lines" ("tenant_id", "id");
alter table "better_supabase"."rfq_lines" enable row level security;
grant select on "better_supabase"."rfq_lines" to authenticated;
grant all on "better_supabase"."rfq_lines" to service_role;
create policy bsb_rfq_lines_read on "better_supabase"."rfq_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier invited to quote. supplier_type and supplier_id name a contacts
-- party (or another config.recordTypes record without the contacts block).
-- better_supabase.rfq_suppliers is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rfq_suppliers" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rfq_suppliers" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rfq_suppliers" add column if not exists "rfq_id" uuid;
alter table "better_supabase"."rfq_suppliers" add column if not exists "supplier_type" text constraint bsb_rfq_suppliers_supplier_type_check check (length("supplier_type") >= 1 and length("supplier_type") <= 100);
alter table "better_supabase"."rfq_suppliers" add column if not exists "supplier_id" text constraint bsb_rfq_suppliers_supplier_id_check check (length("supplier_id") >= 1 and length("supplier_id") <= 200);
alter table "better_supabase"."rfq_suppliers" add column if not exists "status" text not null default 'invited' constraint bsb_rfq_suppliers_status_check check ("status" in ('invited', 'declined', 'quoted'));
alter table "better_supabase"."rfq_suppliers" add column if not exists "invited_at" timestamptz not null default now();
alter table "better_supabase"."rfq_suppliers" add column if not exists "responded_at" timestamptz;
create index if not exists "rfq_suppliers_id_idx" on "better_supabase"."rfq_suppliers" ("id");
create unique index if not exists "bsb_rfq_suppliers_tenant_id_key" on "better_supabase"."rfq_suppliers" ("tenant_id", "id");
alter table "better_supabase"."rfq_suppliers" enable row level security;
grant select on "better_supabase"."rfq_suppliers" to authenticated;
grant all on "better_supabase"."rfq_suppliers" to service_role;
create policy bsb_rfq_suppliers_read on "better_supabase"."rfq_suppliers"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier's answer. One quote per invitation; recording again replaces its
-- prices and raises the revision. total_amount is minor units of the request's
-- currency.
-- better_supabase.rfq_quotes is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rfq_quotes" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rfq_quotes" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rfq_quotes" add column if not exists "rfq_id" uuid;
alter table "better_supabase"."rfq_quotes" add column if not exists "invitation_id" uuid;
alter table "better_supabase"."rfq_quotes" add column if not exists "status" text not null default 'submitted' constraint bsb_rfq_quotes_status_check check ("status" in ('submitted', 'withdrawn', 'awarded', 'rejected'));
alter table "better_supabase"."rfq_quotes" add column if not exists "total_amount" bigint constraint bsb_rfq_quotes_total_amount_check check ("total_amount" >= 0);
alter table "better_supabase"."rfq_quotes" add column if not exists "lead_time_days" integer constraint bsb_rfq_quotes_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0);
alter table "better_supabase"."rfq_quotes" add column if not exists "valid_until" date;
alter table "better_supabase"."rfq_quotes" add column if not exists "notes" text constraint bsb_rfq_quotes_notes_check check ("notes" is null or length("notes") <= 4000);
alter table "better_supabase"."rfq_quotes" add column if not exists "revision" integer not null default 1;
alter table "better_supabase"."rfq_quotes" add column if not exists "submitted_by" uuid;
alter table "better_supabase"."rfq_quotes" add column if not exists "submitted_at" timestamptz not null default now();
alter table "better_supabase"."rfq_quotes" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "rfq_quotes_id_idx" on "better_supabase"."rfq_quotes" ("id");
create unique index if not exists "bsb_rfq_quotes_tenant_id_key" on "better_supabase"."rfq_quotes" ("tenant_id", "id");
create index if not exists "rfq_quotes_invitation_idx" on "better_supabase"."rfq_quotes" ("invitation_id");
alter table "better_supabase"."rfq_quotes" enable row level security;
grant select on "better_supabase"."rfq_quotes" to authenticated;
grant all on "better_supabase"."rfq_quotes" to service_role;
create policy bsb_rfq_quotes_read on "better_supabase"."rfq_quotes"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- The unit price of one requested line in a quote, in minor units. A quote
-- need not price every line, but only a complete quote can be awarded.
-- better_supabase.rfq_quote_lines is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rfq_quote_lines" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rfq_quote_lines" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rfq_quote_lines" add column if not exists "quote_id" uuid;
alter table "better_supabase"."rfq_quote_lines" add column if not exists "line_id" uuid;
alter table "better_supabase"."rfq_quote_lines" add column if not exists "unit_amount" bigint constraint bsb_rfq_quote_lines_unit_amount_check check ("unit_amount" >= 0);
alter table "better_supabase"."rfq_quote_lines" add column if not exists "lead_time_days" integer constraint bsb_rfq_quote_lines_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0);
create index if not exists "rfq_quote_lines_id_idx" on "better_supabase"."rfq_quote_lines" ("id");
create unique index if not exists "bsb_rfq_quote_lines_tenant_id_key" on "better_supabase"."rfq_quote_lines" ("tenant_id", "id");
create index if not exists "rfq_quote_lines_line_idx" on "better_supabase"."rfq_quote_lines" ("line_id");
alter table "better_supabase"."rfq_quote_lines" enable row level security;
grant select on "better_supabase"."rfq_quote_lines" to authenticated;
grant all on "better_supabase"."rfq_quote_lines" to service_role;
create policy bsb_rfq_quote_lines_read on "better_supabase"."rfq_quote_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));


-- Creates a draft request for quotation and numbers it (RFQ-1, or the
-- numbering block's format for rfq). input is { title, currency, dueAt, notes };
-- currency is an ISO 4217 code. lines is [{ description, variantId, quantity,
-- unit }]; a variantId (inventory) is only needed to award into a purchase
-- order. Needs rfqs.write.
create or replace function "better_supabase"."create_rfq"(tenant uuid, input jsonb, lines jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_seq bigint;
  v_number text;
  v_input jsonb := coalesce(create_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_rfq.tenant is not null and coalesce(better_supabase.can('tenant', create_rfq.tenant, 'rfqs.write'), false))) then
    raise exception 'not allowed to create requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_create"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using create_rfq.tenant, create_rfq.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant;
      v_number := 'RFQ-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."tenant_id" = create_rfq.tenant;
  v_number := 'RFQ-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."rfqs" ("tenant_id", "number", "sequence", "title", "currency", "due_at", "notes", "created_by")
    values (create_rfq.tenant, v_number, v_seq, trim(v_input ->> 'title'), upper(trim(v_input ->> 'currency')),
      (v_input ->> 'dueAt')::timestamptz, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if jsonb_typeof(create_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(create_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'create_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select create_rfq.tenant, v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(create_rfq.lines) with ordinality as t(e, ord);
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Changes a draft: input is the same object as create_rfq (omitted keys stay),
-- lines replaces every line when given. Needs rfqs.write.
create or replace function "better_supabase"."update_rfq"(rfq_id uuid, input jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_input jsonb := coalesce(update_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = update_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can change' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    update "better_supabase"."rfqs" x set
      "title" = coalesce(trim(v_input ->> 'title'), x."title"),
      "currency" = coalesce(upper(trim(v_input ->> 'currency')), x."currency"),
      "due_at" = case when v_input ? 'dueAt' then (v_input ->> 'dueAt')::timestamptz else x."due_at" end,
      "notes" = case when v_input ? 'notes' then nullif(trim(v_input ->> 'notes'), '') else x."notes" end,
      "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if update_rfq.lines is not null then
    if jsonb_typeof(update_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(update_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'update_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
    delete from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id";
    begin
      insert into "better_supabase"."rfq_lines" ("tenant_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select v_row."tenant_id", v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(update_rfq.lines) with ordinality as t(e, ord);
    exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
      raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
    end;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- One request with its lines, invited suppliers and quotes (each with its
-- prices).
create or replace function "better_supabase"."get_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = get_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rfq"(uuid) to authenticated, service_role;

-- Requests, newest first. filters is { status (a value or a list of them), sort,
-- direction, facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rfqs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rfqs.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_rfqs.tenant is not null and coalesce(better_supabase.can('tenant', list_rfqs.tenant, 'rfqs.read'), false))) then
    raise exception 'not allowed to read requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'RFQ_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'dueAt') then
    raise exception 'sort is one of number, dueAt' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."rfqs" x
      where x."tenant_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rfqs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rfqs"(uuid, jsonb) to authenticated, service_role;

-- Invites a supplier to quote on a draft or open request. With the contacts
-- block the supplier must be a company or person that holds the supplier role
-- and is not blocked. Needs rfqs.write.
create or replace function "better_supabase"."invite_rfq_supplier"(rfq_id uuid, supplier_type text, supplier_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = invite_rfq_supplier.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to invite suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'open') then
    raise exception 'suppliers can only be invited while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(invite_rfq_supplier.supplier_type), '') = '' or coalesce(trim(invite_rfq_supplier.supplier_id), '') = '' then
    raise exception 'a supplier needs a type and an id' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_suppliers" ("tenant_id", "rfq_id", "supplier_type", "supplier_id")
    values (v_row."tenant_id", v_row."id", trim(invite_rfq_supplier.supplier_type), trim(invite_rfq_supplier.supplier_id))
    returning * into v_invitation;
  exception when unique_violation then
    raise exception 'this supplier is already invited' using errcode = '22023', hint = 'RFQ_INVALID';
  when check_violation then
    raise exception 'a supplier needs a type of up to 100 and an id of up to 200 characters' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) to authenticated, service_role;

-- Records that an invited supplier will not quote. Needs rfqs.write.
create or replace function "better_supabase"."decline_rfq_supplier"(invitation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_invitation "better_supabase"."rfq_suppliers";
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" x where x."id" = decline_rfq_supplier.invitation_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change invited suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select r."status" into v_status from "better_supabase"."rfqs" r where r."id" = v_invitation."rfq_id";
  if v_status not in ('draft', 'open') then
    raise exception 'a supplier can only decline while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if v_invitation."status" <> 'invited' then
    raise exception 'only a supplier that has not quoted can decline' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_suppliers" x set "status" = 'declined', "responded_at" = now()
  where x."id" = v_invitation."id" returning * into v_invitation;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."decline_rfq_supplier"(uuid) from public, anon;
grant execute on function "better_supabase"."decline_rfq_supplier"(uuid) to authenticated, service_role;

-- Opens a draft for quotes. It needs at least one line and one invited
-- supplier. Needs rfqs.write.
create or replace function "better_supabase"."open_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = open_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to open requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can be opened' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if not exists (select 1 from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id")
    or not exists (select 1 from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id") then
    raise exception 'a request needs a line and an invited supplier before it opens' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'open', "opened_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."open_rfq"(uuid) to authenticated, service_role;

-- Stops taking quotes on an open request so the quotes can be compared and
-- one awarded. Needs rfqs.write.
create or replace function "better_supabase"."close_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = close_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to close requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'only an open request can be closed' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."close_rfq"(uuid) to authenticated, service_role;

-- Cancels a request that is not awarded and says why. Needs rfqs.manage.
create or replace function "better_supabase"."cancel_rfq"(rfq_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = cancel_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to cancel requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" in ('awarded', 'cancelled') then
    raise exception 'an awarded or cancelled request cannot be cancelled' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(cancel_rfq.reason), '') = '' or length(cancel_rfq.reason) > 500 then
    raise exception 'a reason of 1 to 500 characters is required' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'cancelled', "cancel_reason" = trim(cancel_rfq.reason), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rfq"(uuid, text) from public, anon;
grant execute on function "better_supabase"."cancel_rfq"(uuid, text) to authenticated, service_role;


-- Records a supplier's quote, or replaces its earlier one (the revision goes
-- up). input is { leadTimeDays, validUntil, notes }; lines is [{ lineId,
-- unitAmount, leadTimeDays }] with unitAmount in minor units of the request's
-- currency. The request must be open and the supplier invited. The total is
-- the sum of unit amount times quantity. Needs rfqs.write.
create or replace function "better_supabase"."record_rfq_quote"(rfq_id uuid, invitation_id uuid, input jsonb, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
  v_quote "better_supabase"."rfq_quotes";
  v_input jsonb := coalesce(record_rfq_quote.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = record_rfq_quote.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to record quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'quotes can only be recorded on an open request' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" y
  where y."id" = record_rfq_quote.invitation_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if v_invitation."status" = 'declined' then
    raise exception 'this supplier declined to quote' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if jsonb_typeof(record_rfq_quote.lines) is distinct from 'array' or jsonb_array_length(record_rfq_quote.lines) = 0
    or exists (
      select 1 from jsonb_array_elements(record_rfq_quote.lines) e
      where jsonb_typeof(e) is distinct from 'object'
        or coalesce(e ->> 'lineId', '') !~ '^[0-9a-fA-F-]{36}$'
        or coalesce(e ->> 'unitAmount', '') !~ '^[0-9]{1,18}$'
    )
    or (select count(distinct e ->> 'lineId') from jsonb_array_elements(record_rfq_quote.lines) e) <> jsonb_array_length(record_rfq_quote.lines) then
    raise exception 'lines must be a non-empty list with a unique lineId and a unitAmount in minor units each' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_rfq_quote.lines) e
    where not exists (select 1 from "better_supabase"."rfq_lines" y where y."id" = (e ->> 'lineId')::uuid and y."rfq_id" = v_row."id")
  ) then
    raise exception 'a lineId is not a line of this request' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_quote_record"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using record_rfq_quote.rfq_id, record_rfq_quote.input;
    end if;
  end;
  begin
    select * into v_quote from "better_supabase"."rfq_quotes" y
    where y."rfq_id" = v_row."id" and y."invitation_id" = v_invitation."id" for update;
    if found then
      delete from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id";
      update "better_supabase"."rfq_quotes" y set "status" = 'submitted', "total_amount" = 0,
        "lead_time_days" = (v_input ->> 'leadTimeDays')::integer, "valid_until" = (v_input ->> 'validUntil')::date,
        "notes" = nullif(trim(v_input ->> 'notes'), ''), "revision" = y."revision" + 1,
        "submitted_by" = auth.uid(), "submitted_at" = now(), "updated_at" = now()
      where y."id" = v_quote."id" returning * into v_quote;
    else
      insert into "better_supabase"."rfq_quotes" ("tenant_id", "rfq_id", "invitation_id", "total_amount", "lead_time_days", "valid_until", "notes", "submitted_by")
      values (v_row."tenant_id", v_row."id", v_invitation."id", 0, (v_input ->> 'leadTimeDays')::integer,
        (v_input ->> 'validUntil')::date, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
      returning * into v_quote;
    end if;
    insert into "better_supabase"."rfq_quote_lines" ("tenant_id", "quote_id", "line_id", "unit_amount", "lead_time_days")
    select v_row."tenant_id", v_quote."id", (e ->> 'lineId')::uuid, (e ->> 'unitAmount')::bigint, (e ->> 'leadTimeDays')::integer
    from jsonb_array_elements(record_rfq_quote.lines) e;
    update "better_supabase"."rfq_quotes" y set "total_amount" = coalesce((
      select round(sum(z."unit_amount" * ln."quantity"))::bigint
      from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_lines" ln on ln."id" = z."line_id" where z."quote_id" = y."id"
    ), 0)
    where y."id" = v_quote."id" returning * into v_quote;
  exception when check_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    raise exception 'a quote needs a leadTimeDays of zero or more, a valid validUntil, notes of up to 4000 and unit amounts in minor units' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  update "better_supabase"."rfq_suppliers" y set "status" = 'quoted', "responded_at" = now() where y."id" = v_invitation."id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_quote_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_quote."id";
    end if;
  end;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at") || jsonb_build_object('lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a submitted quote of an open request; the supplier can quote
-- again. Needs rfqs.write.
create or replace function "better_supabase"."withdraw_rfq_quote"(quote_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_quote "better_supabase"."rfq_quotes";
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = withdraw_rfq_quote.quote_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_quote."tenant_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to withdraw quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id";
  if v_row."status" <> 'open' or v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote of an open request can be withdrawn' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = 'withdrawn', "updated_at" = now()
  where y."id" = v_quote."id" returning * into v_quote;
  update "better_supabase"."rfq_suppliers" y set "status" = 'invited' where y."id" = v_quote."invitation_id";
  null;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at");
end;
$$;
revoke execute on function "better_supabase"."withdraw_rfq_quote"(uuid) from public, anon;
grant execute on function "better_supabase"."withdraw_rfq_quote"(uuid) to authenticated, service_role;

-- The quotes side by side. lines has one entry per requested line with every
-- live quote's unit price and line total (lowest marks the best price); quotes
-- has one entry per live quote with its total, whether it prices every line
-- (complete) and whether it is the lowest complete total. Amounts are minor
-- units as text.
create or replace function "better_supabase"."compare_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = compare_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'currency', v_row."currency", 'rfqId', v_row."id",
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'lineId', ln."id", 'ordinal', ln."ordinal", 'description', ln."description", 'quantity', ln."quantity",
        'offers', coalesce((
          select jsonb_agg(jsonb_build_object(
            'quoteId', y."id", 'invitationId', y."invitation_id", 'unitAmount', z."unit_amount"::text,
            'lineTotal', round(z."unit_amount" * ln."quantity")::bigint::text,
            'leadTimeDays', coalesce(z."lead_time_days", y."lead_time_days"),
            'lowest', z."unit_amount" = (
              select min(z2."unit_amount") from "better_supabase"."rfq_quote_lines" z2 join "better_supabase"."rfq_quotes" y2 on y2."id" = z2."quote_id"
              where z2."line_id" = ln."id" and y2."status" in ('submitted', 'awarded')
            )
          ) order by z."unit_amount", y."submitted_at", y."id")
          from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_quotes" y on y."id" = z."quote_id"
          where z."line_id" = ln."id" and y."status" in ('submitted', 'awarded')
        ), '[]'::jsonb)
      ) order by ln."ordinal")
      from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id"
    ), '[]'::jsonb),
    'quotes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'quoteId', c.id, 'invitationId', c.invitation_id, 'supplierType', c.supplier_type, 'supplierId', c.supplier_id,
        'status', c.status, 'total', c.total::text, 'leadTimeDays', c.lead_time_days, 'validUntil', c.valid_until,
        'complete', c.complete,
        'lowest', c.complete and c.total = c.best
      ) order by c.total, c.submitted_at, c.id)
      from (
        select d.*, min(d.total) filter (where d.complete) over () as best
        from (
        select y."id" as id, y."invitation_id" as invitation_id, i."supplier_type" as supplier_type,
          i."supplier_id" as supplier_id, y."status" as status, y."total_amount" as total,
          y."lead_time_days" as lead_time_days, y."valid_until" as valid_until, y."submitted_at" as submitted_at,
          (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id")
            = (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") as complete
        from "better_supabase"."rfq_quotes" y join "better_supabase"."rfq_suppliers" i on i."id" = y."invitation_id"
        where y."rfq_id" = v_row."id" and y."status" in ('submitted', 'awarded')
        ) d
      ) c
    ), '[]'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."compare_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."compare_rfq"(uuid) to authenticated, service_role;

-- Awards a closed or open request to one complete quote: the quote becomes
-- awarded, the other live quotes rejected and the request awarded. With a
-- location (and the inventory block) a draft purchase order for the quote's
-- supplier and prices is created and its id kept on the request; every line
-- then needs a variantId. Needs rfqs.manage and, for the purchase order, the
-- inventory purchase permission.
-- @bsb-human-only
create or replace function "better_supabase"."award_rfq"(rfq_id uuid, quote_id uuid, location uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_quote "better_supabase"."rfq_quotes";
  v_invitation "better_supabase"."rfq_suppliers";
  v_order uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = award_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to award requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('open', 'closed') then
    raise exception 'only an open or closed request can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = award_rfq.quote_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id")
    <> (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") then
    raise exception 'only a quote that prices every line can be awarded' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_award"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using award_rfq.rfq_id, award_rfq.quote_id;
    end if;
  end;
  select * into v_invitation from "better_supabase"."rfq_suppliers" i where i."id" = v_quote."invitation_id";
  if award_rfq.location is not null then
    raise exception 'a location needs the purchase order functions of the inventory block to create a purchase order' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = case when y."id" = v_quote."id" then 'awarded' else 'rejected' end, "updated_at" = now()
  where y."rfq_id" = v_row."id" and y."status" = 'submitted';
  update "better_supabase"."rfqs" x set "status" = 'awarded', "awarded_quote_id" = v_quote."id", "purchase_order_id" = v_order,
    "awarded_at" = now(), "closed_at" = coalesce(x."closed_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;

  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_award"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) to authenticated, service_role;

-- The rfq status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'draft>open' then 'open'
        when 'open>closed' then 'close'
        when 'open>awarded' then 'award'
        when 'closed>awarded' then 'award'
        when 'draft>cancelled' then 'cancel'
        when 'open>cancelled' then 'cancel'
        when 'closed>cancelled' then 'cancel'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award') or (v_move is null and v_to in ('awarded')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_status"() from public, anon, authenticated;
create trigger "bsb_rfq_status_guard" after update on "better_supabase"."rfqs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_status"();
create trigger "bsb_rfq_status_insert_guard" after insert on "better_supabase"."rfqs"
for each row when (new."status"::text in ('awarded'))
execute function "better_supabase"."guard_rfq_status"();

-- The rfq_quote status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_quote_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'withdrawn>submitted' then 'resubmit'
        when 'submitted>withdrawn' then 'withdraw'
        when 'submitted>awarded' then 'award'
        when 'submitted>rejected' then 'reject'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award', 'reject') or (v_move is null and v_to in ('awarded', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_quote_status"() from public, anon, authenticated;
create trigger "bsb_rfq_quote_status_guard" after update on "better_supabase"."rfq_quotes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_quote_status"();
create trigger "bsb_rfq_quote_status_insert_guard" after insert on "better_supabase"."rfq_quotes"
for each row when (new."status"::text in ('awarded', 'rejected'))
execute function "better_supabase"."guard_rfq_quote_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rfqs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfqs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfqs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfqs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_suppliers" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_suppliers" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_suppliers" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_suppliers" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quotes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quotes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quotes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quotes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quote_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quote_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quote_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quote_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."rfqs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rfq_quotes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block-data rfqs
-- @bsb-hash sha256:4f060bda0baa0954c3319bfb338686aa96c7946ee6b9106908b1bba5bf406eaa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rfqs', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block rfqs@1 managed
-- @bsb-hash sha256:1bdb0a5ec77a261ce8215a097f9d85ecc3a92138e4c55cb51849863dc98da50d
-- Requests for quotation to invited suppliers, their quotes per line, a side by side comparison and an award that marks the winner and can create the purchase order.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Requests for quotation: lines to price, invited suppliers, their quotes, a
-- comparison and an award that can create the purchase order.

-- A request for quotation sent to suppliers. The number is RFQ-1, RFQ-2 and so
-- on, or the numbering block's format. awarded_quote_id and purchase_order_id
-- are set when the request is awarded.
create table "better_supabase"."rfqs" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "number" text not null,
  "sequence" bigint not null,
  "title" text not null constraint bsb_rfqs_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'draft' constraint bsb_rfqs_status_check check ("status" in ('draft', 'open', 'closed', 'awarded', 'cancelled')),
  "currency" text not null constraint bsb_rfqs_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "due_at" timestamptz,
  "notes" text constraint bsb_rfqs_notes_check check ("notes" is null or length("notes") <= 4000),
  "awarded_quote_id" uuid,
  "purchase_order_id" uuid,
  "cancel_reason" text constraint bsb_rfqs_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 500),
  "opened_at" timestamptz,
  "closed_at" timestamptz,
  "awarded_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "sequence")
);
create index "rfqs_list_idx" on "better_supabase"."rfqs" ("org_id", "sequence" desc, "id");
create index "rfqs_status_idx" on "better_supabase"."rfqs" ("org_id", "status");
alter table "better_supabase"."rfqs" enable row level security;
revoke all on "better_supabase"."rfqs" from public, anon, authenticated;
grant select on "better_supabase"."rfqs" to authenticated;
grant all on "better_supabase"."rfqs" to service_role;
create policy bsb_rfqs_read on "better_supabase"."rfqs"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- What is requested: a description, optionally a product variant of the
-- inventory block (needed to award into a purchase order), and a quantity.
create table "better_supabase"."rfq_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "ordinal" integer not null constraint bsb_rfq_lines_ordinal_check check ("ordinal" > 0),
  "description" text not null constraint bsb_rfq_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "variant_id" uuid,
  "quantity" numeric not null constraint bsb_rfq_lines_quantity_check check ("quantity" > 0),
  "unit" text constraint bsb_rfq_lines_unit_check check ("unit" is null or length("unit") <= 40),
  unique ("rfq_id", "ordinal")
);
alter table "better_supabase"."rfq_lines" enable row level security;
revoke all on "better_supabase"."rfq_lines" from public, anon, authenticated;
grant select on "better_supabase"."rfq_lines" to authenticated;
grant all on "better_supabase"."rfq_lines" to service_role;
create policy bsb_rfq_lines_read on "better_supabase"."rfq_lines"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier invited to quote. supplier_type and supplier_id name a contacts
-- party (or another config.recordTypes record without the contacts block).
create table "better_supabase"."rfq_suppliers" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "supplier_type" text not null constraint bsb_rfq_suppliers_supplier_type_check check (length("supplier_type") >= 1 and length("supplier_type") <= 100),
  "supplier_id" text not null constraint bsb_rfq_suppliers_supplier_id_check check (length("supplier_id") >= 1 and length("supplier_id") <= 200),
  "status" text not null default 'invited' constraint bsb_rfq_suppliers_status_check check ("status" in ('invited', 'declined', 'quoted')),
  "invited_at" timestamptz not null default now(),
  "responded_at" timestamptz,
  unique ("rfq_id", "supplier_type", "supplier_id")
);
alter table "better_supabase"."rfq_suppliers" enable row level security;
revoke all on "better_supabase"."rfq_suppliers" from public, anon, authenticated;
grant select on "better_supabase"."rfq_suppliers" to authenticated;
grant all on "better_supabase"."rfq_suppliers" to service_role;
create policy bsb_rfq_suppliers_read on "better_supabase"."rfq_suppliers"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- A supplier's answer. One quote per invitation; recording again replaces its
-- prices and raises the revision. total_amount is minor units of the request's
-- currency.
create table "better_supabase"."rfq_quotes" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "rfq_id" uuid not null references "better_supabase"."rfqs" ("id") on delete cascade,
  "invitation_id" uuid not null references "better_supabase"."rfq_suppliers" ("id") on delete cascade,
  "status" text not null default 'submitted' constraint bsb_rfq_quotes_status_check check ("status" in ('submitted', 'withdrawn', 'awarded', 'rejected')),
  "total_amount" bigint not null constraint bsb_rfq_quotes_total_amount_check check ("total_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quotes_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  "valid_until" date,
  "notes" text constraint bsb_rfq_quotes_notes_check check ("notes" is null or length("notes") <= 4000),
  "revision" integer not null default 1,
  "submitted_by" uuid,
  "submitted_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("rfq_id", "invitation_id")
);
create index "rfq_quotes_invitation_idx" on "better_supabase"."rfq_quotes" ("invitation_id");
alter table "better_supabase"."rfq_quotes" enable row level security;
revoke all on "better_supabase"."rfq_quotes" from public, anon, authenticated;
grant select on "better_supabase"."rfq_quotes" to authenticated;
grant all on "better_supabase"."rfq_quotes" to service_role;
create policy bsb_rfq_quotes_read on "better_supabase"."rfq_quotes"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));

-- The unit price of one requested line in a quote, in minor units. A quote
-- need not price every line, but only a complete quote can be awarded.
create table "better_supabase"."rfq_quote_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "quote_id" uuid not null references "better_supabase"."rfq_quotes" ("id") on delete cascade,
  "line_id" uuid not null references "better_supabase"."rfq_lines" ("id") on delete cascade,
  "unit_amount" bigint not null constraint bsb_rfq_quote_lines_unit_amount_check check ("unit_amount" >= 0),
  "lead_time_days" integer constraint bsb_rfq_quote_lines_lead_time_days_check check ("lead_time_days" is null or "lead_time_days" >= 0),
  unique ("quote_id", "line_id")
);
create index "rfq_quote_lines_line_idx" on "better_supabase"."rfq_quote_lines" ("line_id");
alter table "better_supabase"."rfq_quote_lines" enable row level security;
revoke all on "better_supabase"."rfq_quote_lines" from public, anon, authenticated;
grant select on "better_supabase"."rfq_quote_lines" to authenticated;
grant all on "better_supabase"."rfq_quote_lines" to service_role;
create policy bsb_rfq_quote_lines_read on "better_supabase"."rfq_quote_lines"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))));


-- Creates a draft request for quotation and numbers it (RFQ-1, or the
-- numbering block's format for rfq). input is { title, currency, dueAt, notes };
-- currency is an ISO 4217 code. lines is [{ description, variantId, quantity,
-- unit }]; a variantId (inventory) is only needed to award into a purchase
-- order. Needs rfqs.write.
create or replace function "better_supabase"."create_rfq"(tenant uuid, input jsonb, lines jsonb default '[]')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_seq bigint;
  v_number text;
  v_input jsonb := coalesce(create_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_rfq.tenant is not null and coalesce(better_supabase.can('tenant', create_rfq.tenant, 'rfqs.write'), false))) then
    raise exception 'not allowed to create requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_create"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using create_rfq.tenant, create_rfq.input;
    end if;
  end;
  if (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end) is not null then
    v_number := (case when split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 1) = 'rfq' then nullif(split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 2), '') end);
    if better_supabase.import_run() is null then
      raise exception 'a fixed number is only accepted during an import' using errcode = '42501', hint = 'NUMBER_FIXED_FORBIDDEN';
    end if;
    v_seq := coalesce(substring(v_number from '([0-9]+)$')::bigint, 0);
    if split_part(coalesce(current_setting('better_supabase.fixed_number', true), ''), chr(31), 3) = 'next_free' and exists (select 1 from "better_supabase"."rfqs" x where x."org_id" = create_rfq.tenant and x."sequence" = v_seq) then
      perform set_config('better_supabase.number_reassigned', v_number, true);
      perform set_config('better_supabase.fixed_number', '', true);
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
      select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."org_id" = create_rfq.tenant;
      v_number := 'RFQ-' || v_seq::text;
    else
      perform set_config('better_supabase.fixed_number', '', true);
    end if;
  else
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(create_rfq.tenant::text || ':rfq', 0));
  select coalesce(max(x."sequence"), 0) + 1 into v_seq from "better_supabase"."rfqs" x where x."org_id" = create_rfq.tenant;
  v_number := 'RFQ-' || v_seq::text;
  end if;
  begin
    insert into "better_supabase"."rfqs" ("org_id", "number", "sequence", "title", "currency", "due_at", "notes", "created_by")
    values (create_rfq.tenant, v_number, v_seq, trim(v_input ->> 'title'), upper(trim(v_input ->> 'currency')),
      (v_input ->> 'dueAt')::timestamptz, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if jsonb_typeof(create_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(create_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'create_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_lines" ("org_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select create_rfq.tenant, v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(create_rfq.lines) with ordinality as t(e, ord);
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Changes a draft: input is the same object as create_rfq (omitted keys stay),
-- lines replaces every line when given. Needs rfqs.write.
create or replace function "better_supabase"."update_rfq"(rfq_id uuid, input jsonb, lines jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_input jsonb := coalesce(update_rfq.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = update_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can change' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    update "better_supabase"."rfqs" x set
      "title" = coalesce(trim(v_input ->> 'title'), x."title"),
      "currency" = coalesce(upper(trim(v_input ->> 'currency')), x."currency"),
      "due_at" = case when v_input ? 'dueAt' then (v_input ->> 'dueAt')::timestamptz else x."due_at" end,
      "notes" = case when v_input ? 'notes' then nullif(trim(v_input ->> 'notes'), '') else x."notes" end,
      "updated_at" = now()
    where x."id" = v_row."id" returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'a request needs a title of 1 to 200 characters, a three letter currency, a valid dueAt and notes of up to 4000' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  if update_rfq.lines is not null then
    if jsonb_typeof(update_rfq.lines) is distinct from 'array'
    or exists (select 1 from jsonb_array_elements(update_rfq.lines) e where jsonb_typeof(e) is distinct from 'object') then
    raise exception 'update_rfq: lines must be a list of objects' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
    delete from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id";
    begin
      insert into "better_supabase"."rfq_lines" ("org_id", "rfq_id", "ordinal", "description", "variant_id", "quantity", "unit")
    select v_row."org_id", v_row."id", t.ord::integer, trim(t.e ->> 'description'), (t.e ->> 'variantId')::uuid,
      (t.e ->> 'quantity')::numeric, nullif(trim(t.e ->> 'unit'), '')
    from jsonb_array_elements(update_rfq.lines) with ordinality as t(e, ord);
    exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
      raise exception 'a line needs a description of 1 to 500 characters, a quantity above zero and, when given, a variantId that is a uuid' using errcode = '22023', hint = 'RFQ_INVALID';
    end;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."update_rfq"(uuid, jsonb, jsonb) to authenticated, service_role;

-- One request with its lines, invited suppliers and quotes (each with its
-- prices).
create or replace function "better_supabase"."get_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = get_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'ordinal', y."ordinal", 'description', y."description", 'variantId', y."variant_id", 'quantity', y."quantity", 'unit', y."unit") order by y."ordinal") from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'supplierType', y."supplier_type", 'supplierId', y."supplier_id", 'status', y."status", 'invitedAt', y."invited_at", 'respondedAt', y."responded_at") order by y."invited_at", y."id") from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id"), '[]'::jsonb),
    'quotes', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'rfqId', y."rfq_id", 'invitationId', y."invitation_id", 'status', y."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = y."rfq_id"), 'total', y."total_amount"::text, 'leadTimeDays', y."lead_time_days", 'validUntil', y."valid_until", 'notes', y."notes", 'revision', y."revision", 'submittedBy', y."submitted_by", 'submittedAt', y."submitted_at", 'updatedAt', y."updated_at") || jsonb_build_object('lines', coalesce((
        select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id"
      ), '[]'::jsonb)) order by y."submitted_at", y."id") from "better_supabase"."rfq_quotes" y where y."rfq_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rfq"(uuid) to authenticated, service_role;

-- Requests, newest first. filters is { status (a value or a list of them), sort,
-- direction, facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rfqs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rfqs.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_rfqs.tenant is not null and coalesce(better_supabase.can('tenant', list_rfqs.tenant, 'rfqs.read'), false))) then
    raise exception 'not allowed to read requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'RFQ_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('number', 'dueAt') then
    raise exception 'sort is one of number, dueAt' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."sequence", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."sequence" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'number' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."sequence" <= (v_after ->> 0)::bigint
          and (
            (x."sequence" < (v_after ->> 0)::bigint)
            or (x."sequence" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) asc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'number', x."number", 'title', x."title", 'status', x."status", 'currency', x."currency", 'dueAt', x."due_at", 'notes', x."notes", 'awardedQuoteId', x."awarded_quote_id", 'purchaseOrderId', x."purchase_order_id", 'cancelReason', x."cancel_reason", 'openedAt', x."opened_at", 'closedAt', x."closed_at", 'awardedAt', x."awarded_at", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((coalesce(x."due_at", 'infinity'::timestamptz))::text, (x."sequence")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."due_at", 'infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."due_at", 'infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" < (v_after ->> 1)::bigint)
            or (coalesce(x."due_at", 'infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."sequence" = (v_after ->> 1)::bigint and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by coalesce(x."due_at", 'infinity'::timestamptz) desc, x."sequence" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."rfqs" x
      where x."org_id" = list_rfqs.tenant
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
        and (v_search is null or x."number" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rfqs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rfqs"(uuid, jsonb) to authenticated, service_role;

-- Invites a supplier to quote on a draft or open request. With the contacts
-- block the supplier must be a company or person that holds the supplier role
-- and is not blocked. Needs rfqs.write.
create or replace function "better_supabase"."invite_rfq_supplier"(rfq_id uuid, supplier_type text, supplier_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = invite_rfq_supplier.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to invite suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('draft', 'open') then
    raise exception 'suppliers can only be invited while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(invite_rfq_supplier.supplier_type), '') = '' or coalesce(trim(invite_rfq_supplier.supplier_id), '') = '' then
    raise exception 'a supplier needs a type and an id' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  begin
    insert into "better_supabase"."rfq_suppliers" ("org_id", "rfq_id", "supplier_type", "supplier_id")
    values (v_row."org_id", v_row."id", trim(invite_rfq_supplier.supplier_type), trim(invite_rfq_supplier.supplier_id))
    returning * into v_invitation;
  exception when unique_violation then
    raise exception 'this supplier is already invited' using errcode = '22023', hint = 'RFQ_INVALID';
  when check_violation then
    raise exception 'a supplier needs a type of up to 100 and an id of up to 200 characters' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."invite_rfq_supplier"(uuid, text, text) to authenticated, service_role;

-- Records that an invited supplier will not quote. Needs rfqs.write.
create or replace function "better_supabase"."decline_rfq_supplier"(invitation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_invitation "better_supabase"."rfq_suppliers";
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" x where x."id" = decline_rfq_supplier.invitation_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."org_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."org_id", 'rfqs.read'), false))) then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_invitation."org_id" is not null and coalesce(better_supabase.can('tenant', v_invitation."org_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to change invited suppliers' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select r."status" into v_status from "better_supabase"."rfqs" r where r."id" = v_invitation."rfq_id";
  if v_status not in ('draft', 'open') then
    raise exception 'a supplier can only decline while the request is a draft or open' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if v_invitation."status" <> 'invited' then
    raise exception 'only a supplier that has not quoted can decline' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_suppliers" x set "status" = 'declined', "responded_at" = now()
  where x."id" = v_invitation."id" returning * into v_invitation;
  return jsonb_build_object('id', v_invitation."id", 'rfqId', v_invitation."rfq_id", 'supplierType', v_invitation."supplier_type", 'supplierId', v_invitation."supplier_id", 'status', v_invitation."status", 'invitedAt', v_invitation."invited_at", 'respondedAt', v_invitation."responded_at");
end;
$$;
revoke execute on function "better_supabase"."decline_rfq_supplier"(uuid) from public, anon;
grant execute on function "better_supabase"."decline_rfq_supplier"(uuid) to authenticated, service_role;

-- Opens a draft for quotes. It needs at least one line and one invited
-- supplier. Needs rfqs.write.
create or replace function "better_supabase"."open_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = open_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to open requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'only a draft request can be opened' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if not exists (select 1 from "better_supabase"."rfq_lines" y where y."rfq_id" = v_row."id")
    or not exists (select 1 from "better_supabase"."rfq_suppliers" y where y."rfq_id" = v_row."id") then
    raise exception 'a request needs a line and an invited supplier before it opens' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'open', "opened_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."open_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."open_rfq"(uuid) to authenticated, service_role;

-- Stops taking quotes on an open request so the quotes can be compared and
-- one awarded. Needs rfqs.write.
create or replace function "better_supabase"."close_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = close_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to close requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'only an open request can be closed' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."close_rfq"(uuid) to authenticated, service_role;

-- Cancels a request that is not awarded and says why. Needs rfqs.manage.
create or replace function "better_supabase"."cancel_rfq"(rfq_id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = cancel_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to cancel requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" in ('awarded', 'cancelled') then
    raise exception 'an awarded or cancelled request cannot be cancelled' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if coalesce(trim(cancel_rfq.reason), '') = '' or length(cancel_rfq.reason) > 500 then
    raise exception 'a reason of 1 to 500 characters is required' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfqs" x set "status" = 'cancelled', "cancel_reason" = trim(cancel_rfq.reason), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rfq"(uuid, text) from public, anon;
grant execute on function "better_supabase"."cancel_rfq"(uuid, text) to authenticated, service_role;


-- Records a supplier's quote, or replaces its earlier one (the revision goes
-- up). input is { leadTimeDays, validUntil, notes }; lines is [{ lineId,
-- unitAmount, leadTimeDays }] with unitAmount in minor units of the request's
-- currency. The request must be open and the supplier invited. The total is
-- the sum of unit amount times quantity. Needs rfqs.write.
create or replace function "better_supabase"."record_rfq_quote"(rfq_id uuid, invitation_id uuid, input jsonb, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_invitation "better_supabase"."rfq_suppliers";
  v_quote "better_supabase"."rfq_quotes";
  v_input jsonb := coalesce(record_rfq_quote.input, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = record_rfq_quote.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to record quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'quotes can only be recorded on an open request' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_invitation from "better_supabase"."rfq_suppliers" y
  where y."id" = record_rfq_quote.invitation_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such invited supplier' using errcode = 'P0002', hint = 'RFQ_SUPPLIER_NOT_FOUND';
  end if;
  if v_invitation."status" = 'declined' then
    raise exception 'this supplier declined to quote' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if jsonb_typeof(v_input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if jsonb_typeof(record_rfq_quote.lines) is distinct from 'array' or jsonb_array_length(record_rfq_quote.lines) = 0
    or exists (
      select 1 from jsonb_array_elements(record_rfq_quote.lines) e
      where jsonb_typeof(e) is distinct from 'object'
        or coalesce(e ->> 'lineId', '') !~ '^[0-9a-fA-F-]{36}$'
        or coalesce(e ->> 'unitAmount', '') !~ '^[0-9]{1,18}$'
    )
    or (select count(distinct e ->> 'lineId') from jsonb_array_elements(record_rfq_quote.lines) e) <> jsonb_array_length(record_rfq_quote.lines) then
    raise exception 'lines must be a non-empty list with a unique lineId and a unitAmount in minor units each' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_rfq_quote.lines) e
    where not exists (select 1 from "better_supabase"."rfq_lines" y where y."id" = (e ->> 'lineId')::uuid and y."rfq_id" = v_row."id")
  ) then
    raise exception 'a lineId is not a line of this request' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_quote_record"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using record_rfq_quote.rfq_id, record_rfq_quote.input;
    end if;
  end;
  begin
    select * into v_quote from "better_supabase"."rfq_quotes" y
    where y."rfq_id" = v_row."id" and y."invitation_id" = v_invitation."id" for update;
    if found then
      delete from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id";
      update "better_supabase"."rfq_quotes" y set "status" = 'submitted', "total_amount" = 0,
        "lead_time_days" = (v_input ->> 'leadTimeDays')::integer, "valid_until" = (v_input ->> 'validUntil')::date,
        "notes" = nullif(trim(v_input ->> 'notes'), ''), "revision" = y."revision" + 1,
        "submitted_by" = auth.uid(), "submitted_at" = now(), "updated_at" = now()
      where y."id" = v_quote."id" returning * into v_quote;
    else
      insert into "better_supabase"."rfq_quotes" ("org_id", "rfq_id", "invitation_id", "total_amount", "lead_time_days", "valid_until", "notes", "submitted_by")
      values (v_row."org_id", v_row."id", v_invitation."id", 0, (v_input ->> 'leadTimeDays')::integer,
        (v_input ->> 'validUntil')::date, nullif(trim(v_input ->> 'notes'), ''), auth.uid())
      returning * into v_quote;
    end if;
    insert into "better_supabase"."rfq_quote_lines" ("org_id", "quote_id", "line_id", "unit_amount", "lead_time_days")
    select v_row."org_id", v_quote."id", (e ->> 'lineId')::uuid, (e ->> 'unitAmount')::bigint, (e ->> 'leadTimeDays')::integer
    from jsonb_array_elements(record_rfq_quote.lines) e;
    update "better_supabase"."rfq_quotes" y set "total_amount" = coalesce((
      select round(sum(z."unit_amount" * ln."quantity"))::bigint
      from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_lines" ln on ln."id" = z."line_id" where z."quote_id" = y."id"
    ), 0)
    where y."id" = v_quote."id" returning * into v_quote;
  exception when check_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    raise exception 'a quote needs a leadTimeDays of zero or more, a valid validUntil, notes of up to 4000 and unit amounts in minor units' using errcode = '22023', hint = 'RFQ_INVALID';
  end;
  update "better_supabase"."rfq_suppliers" y set "status" = 'quoted', "responded_at" = now() where y."id" = v_invitation."id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_quote_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_quote."id";
    end if;
  end;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at") || jsonb_build_object('lines', coalesce((
    select jsonb_agg(jsonb_build_object('id', z."id", 'quoteId', z."quote_id", 'lineId', z."line_id", 'unitAmount', z."unit_amount"::text, 'leadTimeDays', z."lead_time_days") order by z."id") from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id"
  ), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_rfq_quote"(uuid, uuid, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a submitted quote of an open request; the supplier can quote
-- again. Needs rfqs.write.
create or replace function "better_supabase"."withdraw_rfq_quote"(quote_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_quote "better_supabase"."rfq_quotes";
  v_row "better_supabase"."rfqs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = withdraw_rfq_quote.quote_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."org_id" is not null and coalesce(better_supabase.can('tenant', v_quote."org_id", 'rfqs.read'), false))) then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_quote."org_id" is not null and coalesce(better_supabase.can('tenant', v_quote."org_id", 'rfqs.write'), false))) then
    raise exception 'not allowed to withdraw quotes' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id";
  if v_row."status" <> 'open' or v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote of an open request can be withdrawn' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = 'withdrawn', "updated_at" = now()
  where y."id" = v_quote."id" returning * into v_quote;
  update "better_supabase"."rfq_suppliers" y set "status" = 'invited' where y."id" = v_quote."invitation_id";
  null;
  return jsonb_build_object('id', v_quote."id", 'rfqId', v_quote."rfq_id", 'invitationId', v_quote."invitation_id", 'status', v_quote."status", 'currency', (select x."currency" from "better_supabase"."rfqs" x where x."id" = v_quote."rfq_id"), 'total', v_quote."total_amount"::text, 'leadTimeDays', v_quote."lead_time_days", 'validUntil', v_quote."valid_until", 'notes', v_quote."notes", 'revision', v_quote."revision", 'submittedBy', v_quote."submitted_by", 'submittedAt', v_quote."submitted_at", 'updatedAt', v_quote."updated_at");
end;
$$;
revoke execute on function "better_supabase"."withdraw_rfq_quote"(uuid) from public, anon;
grant execute on function "better_supabase"."withdraw_rfq_quote"(uuid) to authenticated, service_role;

-- The quotes side by side. lines has one entry per requested line with every
-- live quote's unit price and line total (lowest marks the best price); quotes
-- has one entry per live quote with its total, whether it prices every line
-- (complete) and whether it is the lowest complete total. Amounts are minor
-- units as text.
create or replace function "better_supabase"."compare_rfq"(rfq_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
begin
  select * into v_row from "better_supabase"."rfqs" x where x."id" = compare_rfq.rfq_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'currency', v_row."currency", 'rfqId', v_row."id",
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'lineId', ln."id", 'ordinal', ln."ordinal", 'description', ln."description", 'quantity', ln."quantity",
        'offers', coalesce((
          select jsonb_agg(jsonb_build_object(
            'quoteId', y."id", 'invitationId', y."invitation_id", 'unitAmount', z."unit_amount"::text,
            'lineTotal', round(z."unit_amount" * ln."quantity")::bigint::text,
            'leadTimeDays', coalesce(z."lead_time_days", y."lead_time_days"),
            'lowest', z."unit_amount" = (
              select min(z2."unit_amount") from "better_supabase"."rfq_quote_lines" z2 join "better_supabase"."rfq_quotes" y2 on y2."id" = z2."quote_id"
              where z2."line_id" = ln."id" and y2."status" in ('submitted', 'awarded')
            )
          ) order by z."unit_amount", y."submitted_at", y."id")
          from "better_supabase"."rfq_quote_lines" z join "better_supabase"."rfq_quotes" y on y."id" = z."quote_id"
          where z."line_id" = ln."id" and y."status" in ('submitted', 'awarded')
        ), '[]'::jsonb)
      ) order by ln."ordinal")
      from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id"
    ), '[]'::jsonb),
    'quotes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'quoteId', c.id, 'invitationId', c.invitation_id, 'supplierType', c.supplier_type, 'supplierId', c.supplier_id,
        'status', c.status, 'total', c.total::text, 'leadTimeDays', c.lead_time_days, 'validUntil', c.valid_until,
        'complete', c.complete,
        'lowest', c.complete and c.total = c.best
      ) order by c.total, c.submitted_at, c.id)
      from (
        select d.*, min(d.total) filter (where d.complete) over () as best
        from (
        select y."id" as id, y."invitation_id" as invitation_id, i."supplier_type" as supplier_type,
          i."supplier_id" as supplier_id, y."status" as status, y."total_amount" as total,
          y."lead_time_days" as lead_time_days, y."valid_until" as valid_until, y."submitted_at" as submitted_at,
          (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = y."id")
            = (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") as complete
        from "better_supabase"."rfq_quotes" y join "better_supabase"."rfq_suppliers" i on i."id" = y."invitation_id"
        where y."rfq_id" = v_row."id" and y."status" in ('submitted', 'awarded')
        ) d
      ) c
    ), '[]'::jsonb)
  );
end;
$$;
revoke execute on function "better_supabase"."compare_rfq"(uuid) from public, anon;
grant execute on function "better_supabase"."compare_rfq"(uuid) to authenticated, service_role;

-- Awards a closed or open request to one complete quote: the quote becomes
-- awarded, the other live quotes rejected and the request awarded. With a
-- location (and the inventory block) a draft purchase order for the quote's
-- supplier and prices is created and its id kept on the request; every line
-- then needs a variantId. Needs rfqs.manage and, for the purchase order, the
-- inventory purchase permission.
-- @bsb-human-only
create or replace function "better_supabase"."award_rfq"(rfq_id uuid, quote_id uuid, location uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."rfqs";
  v_quote "better_supabase"."rfq_quotes";
  v_invitation "better_supabase"."rfq_suppliers";
  v_order uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rfqs" x where x."id" = award_rfq.rfq_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.read'), false))) then
    raise exception 'no such request for quotation' using errcode = 'P0002', hint = 'RFQ_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'rfqs.manage'), false))) then
    raise exception 'not allowed to award requests for quotation' using errcode = '42501', hint = 'RFQ_FORBIDDEN';
  end if;
  if v_row."status" not in ('open', 'closed') then
    raise exception 'only an open or closed request can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  select * into v_quote from "better_supabase"."rfq_quotes" y where y."id" = award_rfq.quote_id and y."rfq_id" = v_row."id" for update;
  if not found then
    raise exception 'no such quote' using errcode = 'P0002', hint = 'RFQ_QUOTE_NOT_FOUND';
  end if;
  if v_quote."status" <> 'submitted' then
    raise exception 'only a submitted quote can be awarded' using errcode = '55000', hint = 'RFQ_STATUS';
  end if;
  if (select count(*) from "better_supabase"."rfq_quote_lines" z where z."quote_id" = v_quote."id")
    <> (select count(*) from "better_supabase"."rfq_lines" ln where ln."rfq_id" = v_row."id") then
    raise exception 'only a quote that prices every line can be awarded' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rfq_award"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using award_rfq.rfq_id, award_rfq.quote_id;
    end if;
  end;
  select * into v_invitation from "better_supabase"."rfq_suppliers" i where i."id" = v_quote."invitation_id";
  if award_rfq.location is not null then
    raise exception 'a location needs the purchase order functions of the inventory block to create a purchase order' using errcode = '22023', hint = 'RFQ_INVALID';
  end if;
  update "better_supabase"."rfq_quotes" y set "status" = case when y."id" = v_quote."id" then 'awarded' else 'rejected' end, "updated_at" = now()
  where y."rfq_id" = v_row."id" and y."status" = 'submitted';
  update "better_supabase"."rfqs" x set "status" = 'awarded', "awarded_quote_id" = v_quote."id", "purchase_order_id" = v_order,
    "awarded_at" = now(), "closed_at" = coalesce(x."closed_at", now()), "updated_at" = now()
  where x."id" = v_row."id" returning * into v_row;

  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rfq_award"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'number', v_row."number", 'title', v_row."title", 'status', v_row."status", 'currency', v_row."currency", 'dueAt', v_row."due_at", 'notes', v_row."notes", 'awardedQuoteId', v_row."awarded_quote_id", 'purchaseOrderId', v_row."purchase_order_id", 'cancelReason', v_row."cancel_reason", 'openedAt', v_row."opened_at", 'closedAt', v_row."closed_at", 'awardedAt', v_row."awarded_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."award_rfq"(uuid, uuid, uuid) to authenticated, service_role;

-- The rfq status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'draft>open' then 'open'
        when 'open>closed' then 'close'
        when 'open>awarded' then 'award'
        when 'closed>awarded' then 'award'
        when 'draft>cancelled' then 'cancel'
        when 'open>cancelled' then 'cancel'
        when 'closed>cancelled' then 'cancel'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award') or (v_move is null and v_to in ('awarded')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('open', 'close', 'award', 'cancel') then coalesce(better_supabase.can('tenant', new."org_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_status"() from public, anon, authenticated;
create trigger "bsb_rfq_status_guard" after update on "better_supabase"."rfqs"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_status"();
create trigger "bsb_rfq_status_insert_guard" after insert on "better_supabase"."rfqs"
for each row when (new."status"::text in ('awarded'))
execute function "better_supabase"."guard_rfq_status"();

-- The rfq_quote status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_quote_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'withdrawn>submitted' then 'resubmit'
        when 'submitted>withdrawn' then 'withdraw'
        when 'submitted>awarded' then 'award'
        when 'submitted>rejected' then 'reject'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award', 'reject') or (v_move is null and v_to in ('awarded', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq quote can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('award', 'reject') then coalesce(better_supabase.can('tenant', new."org_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_quote_status"() from public, anon, authenticated;
create trigger "bsb_rfq_quote_status_guard" after update on "better_supabase"."rfq_quotes"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_quote_status"();
create trigger "bsb_rfq_quote_status_insert_guard" after insert on "better_supabase"."rfq_quotes"
for each row when (new."status"::text in ('awarded', 'rejected'))
execute function "better_supabase"."guard_rfq_quote_status"();

-- The rfq_supplier status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_rfq_supplier_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'invited>quoted' then 'quote'
        when 'invited>declined' then 'decline'
        when 'quoted>invited' then 'withdraw'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq supplier can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_rfq_supplier_status"() from public, anon, authenticated;
create trigger "bsb_rfq_supplier_status_guard" after update on "better_supabase"."rfq_suppliers"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_rfq_supplier_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rfqs" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfqs" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfqs" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfqs" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_lines" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_lines" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_lines" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_lines" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_suppliers" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_suppliers" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_suppliers" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_suppliers" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quotes" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quotes" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quotes" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quotes" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rfq_quote_lines" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rfqs.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rfq_quote_lines" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rfq_quote_lines" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rfq_quote_lines" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "rfq_lines_tenant_idx" on "better_supabase"."rfq_lines" ("org_id");
create index "rfq_suppliers_tenant_idx" on "better_supabase"."rfq_suppliers" ("org_id");
create index "rfq_quotes_tenant_idx" on "better_supabase"."rfq_quotes" ("org_id");
create index "rfq_quote_lines_tenant_idx" on "better_supabase"."rfq_quote_lines" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."rfqs"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rfq_quotes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_168_rfqs.sql
-- better-supabase module: rfqs
-- @bsb-block-data rfqs
-- @bsb-hash sha256:4f060bda0baa0954c3319bfb338686aa96c7946ee6b9106908b1bba5bf406eaa
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rfqs', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
