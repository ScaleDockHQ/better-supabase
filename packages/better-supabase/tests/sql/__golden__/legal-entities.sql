-- ==== alone: schema supabase/schemas/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block legal-entities@1 managed
-- @bsb-hash sha256:01f091876fe90f58ef801257c19730b25feeee5d3e8e9aa39ec67d95a537bb3b
-- Several legal entities inside one organization, each with its VAT and chamber numbers, bank account, logo and fiscal settings and one default per organization. Settings resolve from the legal entity to the organization to the code default, and options.on adds a nullable legal_entity_id to invoices, quotes, orders, numbering, accounting, inventory locations and settings; null means the default entity.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Legal entities inside one organization (ADR 0142): their details, the
-- default entity, per-entity settings, and the optional legal_entity_id
-- column on the tables blocks.legal-entities.options.on names.

-- The legal entities of an organization: the companies that issue documents,
-- keep books and pay tax. Contacts, products and members stay shared.
create table "better_supabase"."legal_entities" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "code" text not null constraint bsb_legal_entities_code_check check ("code" ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,31}$'),
  "name" text not null constraint bsb_legal_entities_name_check check (length("name") >= 1 and length("name") <= 200),
  "address" jsonb not null default '{}'::jsonb constraint bsb_legal_entities_address_check check (jsonb_typeof("address") = 'object'),
  "vat_number" text constraint bsb_legal_entities_vat_number_check check ("vat_number" is null or length("vat_number") >= 1 and length("vat_number") <= 50),
  "coc_number" text constraint bsb_legal_entities_coc_number_check check ("coc_number" is null or length("coc_number") >= 1 and length("coc_number") <= 50),
  "iban" text constraint bsb_legal_entities_iban_check check ("iban" is null or length("iban") >= 1 and length("iban") <= 34),
  "bic" text constraint bsb_legal_entities_bic_check check ("bic" is null or length("bic") >= 1 and length("bic") <= 11),
  -- The ISO/IEC 6523 ICD of coc_number's register, such as 0106 for the Dutch
  -- chamber of commerce: four digits.
  "registration_scheme" text constraint bsb_legal_entities_registration_scheme_check check ("registration_scheme" is null or "registration_scheme" ~ '^[0-9]{4}$'),
  "logo_attachment_id" uuid,
  "default_currency" text constraint bsb_legal_entities_default_currency_check check ("default_currency" is null or "default_currency" ~ '^[A-Z]{3}$'),
  -- { "fiscalYearStartMonth": 1 to 12, "taxPeriod": "monthly" or "quarterly" }.
  "fiscal" jsonb not null default '{"fiscalYearStartMonth": 1, "taxPeriod": "quarterly"}'::jsonb constraint bsb_legal_entities_fiscal_check check (jsonb_typeof("fiscal") = 'object'),
  "is_default" boolean not null default false,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "code"),
  unique ("tenant_id", "id"),
  constraint bsb_legal_entities_check check (not ("is_default" and "archived_at" is not null))
);
-- One default entity per organization.
create unique index "legal_entities_default_idx" on "better_supabase"."legal_entities" ("tenant_id") where "is_default";
create index "legal_entities_logo_idx" on "better_supabase"."legal_entities" ("logo_attachment_id") where "logo_attachment_id" is not null;
alter table "better_supabase"."legal_entities" enable row level security;
revoke all on "better_supabase"."legal_entities" from public, anon, authenticated;
grant select on "better_supabase"."legal_entities" to authenticated;
grant all on "better_supabase"."legal_entities" to service_role;
create policy bsb_legal_entities_read on "better_supabase"."legal_entities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));

-- Settings that differ per legal entity; resolve_setting falls back to the
-- organization's setting, then to the code default.
create table "better_supabase"."legal_entity_settings" (
  "tenant_id" uuid not null,
  "legal_entity_id" uuid not null,
  "key" text not null constraint bsb_legal_entity_settings_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "value" jsonb not null,
  "updated_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "updated_at" timestamptz not null default now(),
  primary key ("legal_entity_id", "key"),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete cascade
);
create index "legal_entity_settings_tenant_idx" on "better_supabase"."legal_entity_settings" ("tenant_id", "legal_entity_id");
create index "legal_entity_settings_updated_by_idx" on "better_supabase"."legal_entity_settings" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."legal_entity_settings" enable row level security;
revoke all on "better_supabase"."legal_entity_settings" from public, anon, authenticated;
grant select on "better_supabase"."legal_entity_settings" to authenticated;
grant all on "better_supabase"."legal_entity_settings" to service_role;
create policy bsb_legal_entity_settings_read on "better_supabase"."legal_entity_settings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));




-- The address with its country as an ISO 3166-1 alpha-2 code in upper case.
create or replace function "better_supabase"."legal_entity_address"(address jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_country text;
begin
  if address is null then
    return '{}'::jsonb;
  end if;
  if jsonb_typeof(address) <> 'object' then
    raise exception 'address must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if not address ? 'country' or address -> 'country' = 'null'::jsonb then
    return address;
  end if;
  v_country := upper(btrim(address ->> 'country'));
  if jsonb_typeof(address -> 'country') <> 'string' or v_country !~ '^[A-Z]{2}$' then
    raise exception 'address.country is an ISO 3166-1 alpha-2 code, such as NL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_set(address, '{country}', to_jsonb(v_country));
end;
$$;
revoke execute on function "better_supabase"."legal_entity_address"(jsonb) from public, anon, authenticated;

-- Checks the identifiers a write set, after the write normalized them: the
-- IBAN's ISO 13616 check digits, the BIC's ISO 9362 form, the VAT number's
-- country prefix and the ISO/IEC 6523 ICD of the registration number.
create or replace function "better_supabase"."legal_entity_identifiers"(vat_number text, iban text, bic text, coc_number text, registration_scheme text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if iban is not null and not better_supabase.validate_iban(iban) then
    raise exception 'the IBAN''s check digits don''t match (ISO 13616)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if bic is not null and bic !~ '^[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits (ISO 9362)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if vat_number is not null and vat_number !~ '^[A-Z]{2}[0-9A-Z+*]{2,14}$' then
    raise exception 'a VAT number starts with its two-letter country prefix, such as NL or EL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and registration_scheme !~ '^[0-9]{4}$' then
    raise exception 'registration_scheme is a four-digit ISO/IEC 6523 ICD, such as 0106' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and coc_number is null then
    raise exception 'registration_scheme names the register of coc_number, which is empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_identifiers"(text, text, text, text, text) from public, anon, authenticated;

-- Checks the fiscal settings and fills the defaults: the first month of the
-- fiscal year (1 to 12) and the tax period (monthly or quarterly).
create or replace function "better_supabase"."legal_entity_fiscal"(fiscal jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_month text;
  v_period text;
begin
  if legal_entity_fiscal.fiscal is null or jsonb_typeof(legal_entity_fiscal.fiscal) <> 'object' then
    raise exception 'fiscal must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  v_month := coalesce(legal_entity_fiscal.fiscal ->> 'fiscalYearStartMonth', '1');
  v_period := coalesce(legal_entity_fiscal.fiscal ->> 'taxPeriod', 'quarterly');
  if v_month !~ '^[0-9]{1,2}$' or v_month::integer < 1 or v_month::integer > 12 then
    raise exception 'fiscalYearStartMonth must be a month from 1 to 12' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_period not in ('monthly', 'quarterly') then
    raise exception 'taxPeriod must be monthly or quarterly' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_build_object('fiscalYearStartMonth', v_month::integer, 'taxPeriod', v_period);
end;
$$;
revoke execute on function "better_supabase"."legal_entity_fiscal"(jsonb) from public, anon, authenticated;

-- Creates a legal entity. The first entity of an organization becomes its
-- default, and is_default makes a later one the default instead.

create or replace function "better_supabase"."create_legal_entity"(tenant uuid, code text, name text, address jsonb default null, vat_number text default null, coc_number text default null, iban text default null, bic text default null, logo_attachment_id uuid default null, default_currency text default null, fiscal jsonb default null, is_default boolean default false, registration_scheme text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_legal_entity.tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if nullif(trim(create_legal_entity.code), '') is null or nullif(trim(create_legal_entity.name), '') is null then
    raise exception 'a legal entity needs a code and a name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using create_legal_entity.tenant;
    end if;
  end;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || create_legal_entity.tenant::text, 0));
  if exists (select 1 from "better_supabase"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."code" = trim(create_legal_entity.code)) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  v_default := coalesce(create_legal_entity.is_default, false)
    or not exists (select 1 from "better_supabase"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."is_default");
  if v_default then
    update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = create_legal_entity.tenant and x."is_default";
  end if;
  insert into "better_supabase"."legal_entities" ("tenant_id", "code", "name", "address", "vat_number", "coc_number", "iban", "bic", "logo_attachment_id", "default_currency", "fiscal", "is_default", "registration_scheme")
  values (create_legal_entity.tenant, trim(create_legal_entity.code), trim(create_legal_entity.name), "better_supabase"."legal_entity_address"(create_legal_entity.address),
    nullif(upper(regexp_replace(coalesce(create_legal_entity.vat_number, ''), '[\s.-]', '', 'g')), ''), nullif(trim(create_legal_entity.coc_number), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.iban, ''), '\s', '', 'g')), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.bic, ''), '\s', '', 'g')), ''),
    create_legal_entity.logo_attachment_id, nullif(upper(trim(create_legal_entity.default_currency)), ''),
    "better_supabase"."legal_entity_fiscal"(coalesce(create_legal_entity.fiscal, '{}'::jsonb)), v_default, nullif(trim(create_legal_entity.registration_scheme), ''))
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(v_row."vat_number", v_row."iban", v_row."bic", v_row."coc_number", v_row."registration_scheme");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) to authenticated, service_role;

-- Changes the keys present in patch (code, name, address, vat_number,
-- coc_number, iban, bic, registration_scheme, logo_attachment_id,
-- default_currency, fiscal). Only the identifiers in patch are checked, so an
-- older value doesn't block another change.
create or replace function "better_supabase"."update_legal_entity"(legal_entity_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_old "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."legal_entities" x where x."id" = update_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if update_legal_entity.patch is null or jsonb_typeof(update_legal_entity.patch) <> 'object' then
    raise exception 'patch must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using update_legal_entity.legal_entity_id;
    end if;
  end;
  if update_legal_entity.patch ? 'code' and nullif(trim(update_legal_entity.patch ->> 'code'), '') is null then
    raise exception 'code can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'name' and nullif(trim(update_legal_entity.patch ->> 'name'), '') is null then
    raise exception 'name can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'code' and exists (
    select 1 from "better_supabase"."legal_entities" x
    where x."tenant_id" = v_old."tenant_id" and x."code" = trim(update_legal_entity.patch ->> 'code') and x."id" <> v_old."id"
  ) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  update "better_supabase"."legal_entities" x set
    "code" = case when update_legal_entity.patch ? 'code' then trim(update_legal_entity.patch ->> 'code') else x."code" end,
    "name" = case when update_legal_entity.patch ? 'name' then trim(update_legal_entity.patch ->> 'name') else x."name" end,
    "address" = case when update_legal_entity.patch ? 'address' then "better_supabase"."legal_entity_address"(update_legal_entity.patch -> 'address') else x."address" end,
    "vat_number" = case when update_legal_entity.patch ? 'vat_number' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'vat_number', ''), '[\s.-]', '', 'g')), '') else x."vat_number" end,
    "coc_number" = case when update_legal_entity.patch ? 'coc_number' then nullif(trim(update_legal_entity.patch ->> 'coc_number'), '') else x."coc_number" end,
    "iban" = case when update_legal_entity.patch ? 'iban' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'iban', ''), '\s', '', 'g')), '') else x."iban" end,
    "bic" = case when update_legal_entity.patch ? 'bic' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'bic', ''), '\s', '', 'g')), '') else x."bic" end,
    "registration_scheme" = case when update_legal_entity.patch ? 'registration_scheme' then nullif(trim(update_legal_entity.patch ->> 'registration_scheme'), '') else x."registration_scheme" end,
    "logo_attachment_id" = case when update_legal_entity.patch ? 'logo_attachment_id' then nullif(update_legal_entity.patch ->> 'logo_attachment_id', '')::uuid else x."logo_attachment_id" end,
    "default_currency" = case when update_legal_entity.patch ? 'default_currency' then nullif(upper(trim(update_legal_entity.patch ->> 'default_currency')), '') else x."default_currency" end,
    "fiscal" = case when update_legal_entity.patch ? 'fiscal' then "better_supabase"."legal_entity_fiscal"(x."fiscal" || coalesce(update_legal_entity.patch -> 'fiscal', '{}'::jsonb)) else x."fiscal" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(
    case when update_legal_entity.patch ? 'vat_number' then v_row."vat_number" end,
    case when update_legal_entity.patch ? 'iban' then v_row."iban" end,
    case when update_legal_entity.patch ? 'bic' then v_row."bic" end,
    v_row."coc_number",
    case when update_legal_entity.patch ?| array['registration_scheme', 'coc_number'] then v_row."registration_scheme" end);
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) to authenticated, service_role;

-- Makes an active legal entity the organization's default.
create or replace function "better_supabase"."set_default_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_default_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if v_row."archived_at" is not null then
    raise exception 'an archived legal entity can''t be the default' using errcode = '22023', hint = 'LEGAL_ENTITY_ARCHIVED';
  end if;
  update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
    where x."tenant_id" = v_row."tenant_id" and x."is_default" and x."id" <> v_row."id";
  update "better_supabase"."legal_entities" x set "is_default" = true, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_default_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."set_default_legal_entity"(uuid) to authenticated, service_role;

-- Archives a legal entity, or restores it. The default can't be archived:
-- make another one the default first.
create or replace function "better_supabase"."set_legal_entity_archived"(legal_entity_id uuid, archived boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_archived.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if coalesce(set_legal_entity_archived.archived, true) and v_row."is_default" then
    raise exception 'make another legal entity the default before archiving this one' using errcode = '22023', hint = 'LEGAL_ENTITY_DEFAULT';
  end if;
  update "better_supabase"."legal_entities" x set
    "archived_at" = case when coalesce(set_legal_entity_archived.archived, true) then coalesce(x."archived_at", now()) else null end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = get_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity"(uuid) to authenticated, service_role;

-- The default entity first, then by code. filters is { includeArchived, isDefault,
-- sort, direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749); includeArchived takes true, and archived entities stay out
-- without it.
create or replace function "better_supabase"."list_legal_entities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_legal_entities.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 200), 1), 500);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('isDefault') then
      raise exception 'facet is one of isDefault' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'isDefault' then (x."is_default")::text end) as v
      from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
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
      select 1 from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('code', 'name') then
    raise exception 'sort is one of code, name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."is_default", x."code", x."id") > ((v_after ->> 0)::boolean, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."is_default" asc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."is_default" <= (v_after ->> 0)::boolean
          and (
            (x."is_default" < (v_after ->> 0)::boolean)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" > (v_after ->> 1)::text)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."is_default" desc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."code", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."code" <= (v_after ->> 0)::text
          and (
            (x."code" < (v_after ->> 0)::text)
            or (x."code" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."code" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) to authenticated, service_role;

-- The legal entity a row belongs to: the given one when it is the
-- organization's, otherwise the organization's default. Null means the
-- organization has no legal entity yet, which is how a single-entity
-- organization runs with no configuration. Other modules call this with a
-- legal_entity_id column that may be null.
create or replace function "better_supabase"."legal_entity_of"(tenant uuid, id uuid default null)
returns uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if legal_entity_of.id is not null then
    select x."id" into v_id from "better_supabase"."legal_entities" x
      where x."id" = legal_entity_of.id and x."tenant_id" = legal_entity_of.tenant;
    if v_id is null then
      raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
    end if;
    return v_id;
  end if;
  select x."id" into v_id from "better_supabase"."legal_entities" x
    where x."tenant_id" = legal_entity_of.tenant and x."is_default";
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_of"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."legal_entity_of"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity_settings"(legal_entity_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s."key", s."value"), '{}'::jsonb)
  from "better_supabase"."legal_entity_settings" s
  where s."legal_entity_id" = get_legal_entity_settings.legal_entity_id
$$;
revoke execute on function "better_supabase"."get_legal_entity_settings"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity_settings"(uuid) to authenticated, service_role;

-- Stores one setting of a legal entity. value takes the same envelope as
-- set_organization_setting: { "value": ... }.
create or replace function "better_supabase"."set_legal_entity_setting"(legal_entity_id uuid, key text, value jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_entity_settings" ("tenant_id", "legal_entity_id", "key", "value")
  values (v_tenant, set_legal_entity_setting.legal_entity_id, set_legal_entity_setting.key, coalesce(set_legal_entity_setting.value -> 'value', 'null'::jsonb))
  on conflict ("legal_entity_id", "key") do update
    set "value" = excluded."value", "updated_by" = auth.uid(), "updated_at" = now()
  returning "value" into v_value;
  return v_value;
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."reset_legal_entity_setting"(legal_entity_id uuid, key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = reset_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  delete from "better_supabase"."legal_entity_settings" s
    where s."legal_entity_id" = reset_legal_entity_setting.legal_entity_id and s."key" = reset_legal_entity_setting.key;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) to authenticated, service_role;

-- One setting for a legal entity: its own value, else the organization's
-- value, else { "source": "default", "value": null }, where the caller applies
-- the code default. Without a legal entity the organization's default entity
-- answers. Reads as the caller, so the settings the caller may not read count
-- as unset.
create or replace function "better_supabase"."resolve_setting"(tenant uuid, key text, legal_entity uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entity uuid;
  v_value jsonb;
begin
  v_entity := "better_supabase"."legal_entity_of"(resolve_setting.tenant, resolve_setting.legal_entity);
  if v_entity is not null then
    select s."value" into v_value from "better_supabase"."legal_entity_settings" s
      where s."legal_entity_id" = v_entity and s."key" = resolve_setting.key;
    if found then
      return jsonb_build_object('value', v_value, 'source', 'legal_entity', 'legalEntityId', v_entity);
    end if;
  end if;
  select s."value" into v_value from "better_supabase"."organization_settings" s
    where s."tenant_id" = resolve_setting.tenant and s."key" = resolve_setting.key;
  if found then
    return jsonb_build_object('value', v_value, 'source', 'organization', 'legalEntityId', v_entity);
  end if;
  return jsonb_build_object('value', null, 'source', 'default', 'legalEntityId', v_entity);
end;
$$;
revoke execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."legal_entities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."legal_entity_settings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entity_settings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entity_settings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entity_settings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."legal_entities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."legal_entity_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block-data legal-entities
-- @bsb-hash sha256:2f562e0fc37b73534d82eec86c0b9b2fbd8131c55be9ab68dee46882609313a6
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('legal-entities', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block legal-entities@1 managed
-- @bsb-hash sha256:6525ab0081deda1b8721e346249ad3b14bb3cb598587492c3f67fcea9c6dcf5b
-- Several legal entities inside one organization, each with its VAT and chamber numbers, bank account, logo and fiscal settings and one default per organization. Settings resolve from the legal entity to the organization to the code default, and options.on adds a nullable legal_entity_id to invoices, quotes, orders, numbering, accounting, inventory locations and settings; null means the default entity.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Legal entities inside one organization (ADR 0142): their details, the
-- default entity, per-entity settings, and the optional legal_entity_id
-- column on the tables blocks.legal-entities.options.on names.

-- The legal entities of an organization: the companies that issue documents,
-- keep books and pay tax. Contacts, products and members stay shared.
create table "better_supabase"."legal_entities" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "code" text not null constraint bsb_legal_entities_code_check check ("code" ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,31}$'),
  "name" text not null constraint bsb_legal_entities_name_check check (length("name") >= 1 and length("name") <= 200),
  "address" jsonb not null default '{}'::jsonb constraint bsb_legal_entities_address_check check (jsonb_typeof("address") = 'object'),
  "vat_number" text constraint bsb_legal_entities_vat_number_check check ("vat_number" is null or length("vat_number") >= 1 and length("vat_number") <= 50),
  "coc_number" text constraint bsb_legal_entities_coc_number_check check ("coc_number" is null or length("coc_number") >= 1 and length("coc_number") <= 50),
  "iban" text constraint bsb_legal_entities_iban_check check ("iban" is null or length("iban") >= 1 and length("iban") <= 34),
  "bic" text constraint bsb_legal_entities_bic_check check ("bic" is null or length("bic") >= 1 and length("bic") <= 11),
  -- The ISO/IEC 6523 ICD of coc_number's register, such as 0106 for the Dutch
  -- chamber of commerce: four digits.
  "registration_scheme" text constraint bsb_legal_entities_registration_scheme_check check ("registration_scheme" is null or "registration_scheme" ~ '^[0-9]{4}$'),
  "logo_attachment_id" uuid references "better_supabase"."attachments" ("id") on delete set null,
  "default_currency" text constraint bsb_legal_entities_default_currency_check check ("default_currency" is null or "default_currency" ~ '^[A-Z]{3}$'),
  -- { "fiscalYearStartMonth": 1 to 12, "taxPeriod": "monthly" or "quarterly" }.
  "fiscal" jsonb not null default '{"fiscalYearStartMonth": 1, "taxPeriod": "quarterly"}'::jsonb constraint bsb_legal_entities_fiscal_check check (jsonb_typeof("fiscal") = 'object'),
  "is_default" boolean not null default false,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "code"),
  unique ("tenant_id", "id"),
  constraint bsb_legal_entities_check check (not ("is_default" and "archived_at" is not null))
);
-- One default entity per organization.
create unique index "legal_entities_default_idx" on "better_supabase"."legal_entities" ("tenant_id") where "is_default";
create index "legal_entities_logo_idx" on "better_supabase"."legal_entities" ("logo_attachment_id") where "logo_attachment_id" is not null;
alter table "better_supabase"."legal_entities" enable row level security;
revoke all on "better_supabase"."legal_entities" from public, anon, authenticated;
grant select on "better_supabase"."legal_entities" to authenticated;
grant all on "better_supabase"."legal_entities" to service_role;
create policy bsb_legal_entities_read on "better_supabase"."legal_entities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));

-- Settings that differ per legal entity; resolve_setting falls back to the
-- organization's setting, then to the code default.
create table "better_supabase"."legal_entity_settings" (
  "tenant_id" uuid not null,
  "legal_entity_id" uuid not null,
  "key" text not null constraint bsb_legal_entity_settings_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "value" jsonb not null,
  "updated_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "updated_at" timestamptz not null default now(),
  primary key ("legal_entity_id", "key"),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete cascade
);
create index "legal_entity_settings_tenant_idx" on "better_supabase"."legal_entity_settings" ("tenant_id", "legal_entity_id");
create index "legal_entity_settings_updated_by_idx" on "better_supabase"."legal_entity_settings" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."legal_entity_settings" enable row level security;
revoke all on "better_supabase"."legal_entity_settings" from public, anon, authenticated;
grant select on "better_supabase"."legal_entity_settings" to authenticated;
grant all on "better_supabase"."legal_entity_settings" to service_role;
create policy bsb_legal_entity_settings_read on "better_supabase"."legal_entity_settings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));


alter table "better_supabase"."field_values" add column legal_entity_id uuid;
alter table "better_supabase"."field_values" add constraint "bsb_field_values_legal_entity_fk" foreign key ("tenant_id", legal_entity_id) references "better_supabase"."legal_entities" ("tenant_id", "id") on delete restrict;
create index "bsb_field_values_legal_entity_idx" on "better_supabase"."field_values" ("tenant_id", legal_entity_id) where legal_entity_id is not null;
create unique index "bsb_field_values_entity_key_idx" on "better_supabase"."field_values" ("tenant_id", "subject_type", "subject_id", "definition_id", coalesce(legal_entity_id, '00000000-0000-0000-0000-000000000000'::uuid));


-- The address with its country as an ISO 3166-1 alpha-2 code in upper case.
create or replace function "better_supabase"."legal_entity_address"(address jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_country text;
begin
  if address is null then
    return '{}'::jsonb;
  end if;
  if jsonb_typeof(address) <> 'object' then
    raise exception 'address must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if not address ? 'country' or address -> 'country' = 'null'::jsonb then
    return address;
  end if;
  v_country := upper(btrim(address ->> 'country'));
  if jsonb_typeof(address -> 'country') <> 'string' or v_country !~ '^[A-Z]{2}$' then
    raise exception 'address.country is an ISO 3166-1 alpha-2 code, such as NL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_set(address, '{country}', to_jsonb(v_country));
end;
$$;
revoke execute on function "better_supabase"."legal_entity_address"(jsonb) from public, anon, authenticated;

-- Checks the identifiers a write set, after the write normalized them: the
-- IBAN's ISO 13616 check digits, the BIC's ISO 9362 form, the VAT number's
-- country prefix and the ISO/IEC 6523 ICD of the registration number.
create or replace function "better_supabase"."legal_entity_identifiers"(vat_number text, iban text, bic text, coc_number text, registration_scheme text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if iban is not null and not better_supabase.validate_iban(iban) then
    raise exception 'the IBAN''s check digits don''t match (ISO 13616)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if bic is not null and bic !~ '^[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits (ISO 9362)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if vat_number is not null and vat_number !~ '^[A-Z]{2}[0-9A-Z+*]{2,14}$' then
    raise exception 'a VAT number starts with its two-letter country prefix, such as NL or EL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and registration_scheme !~ '^[0-9]{4}$' then
    raise exception 'registration_scheme is a four-digit ISO/IEC 6523 ICD, such as 0106' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and coc_number is null then
    raise exception 'registration_scheme names the register of coc_number, which is empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_identifiers"(text, text, text, text, text) from public, anon, authenticated;

-- Checks the fiscal settings and fills the defaults: the first month of the
-- fiscal year (1 to 12) and the tax period (monthly or quarterly).
create or replace function "better_supabase"."legal_entity_fiscal"(fiscal jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_month text;
  v_period text;
begin
  if legal_entity_fiscal.fiscal is null or jsonb_typeof(legal_entity_fiscal.fiscal) <> 'object' then
    raise exception 'fiscal must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  v_month := coalesce(legal_entity_fiscal.fiscal ->> 'fiscalYearStartMonth', '1');
  v_period := coalesce(legal_entity_fiscal.fiscal ->> 'taxPeriod', 'quarterly');
  if v_month !~ '^[0-9]{1,2}$' or v_month::integer < 1 or v_month::integer > 12 then
    raise exception 'fiscalYearStartMonth must be a month from 1 to 12' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_period not in ('monthly', 'quarterly') then
    raise exception 'taxPeriod must be monthly or quarterly' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_build_object('fiscalYearStartMonth', v_month::integer, 'taxPeriod', v_period);
end;
$$;
revoke execute on function "better_supabase"."legal_entity_fiscal"(jsonb) from public, anon, authenticated;

-- Creates a legal entity. The first entity of an organization becomes its
-- default, and is_default makes a later one the default instead.

create or replace function "better_supabase"."create_legal_entity"(tenant uuid, code text, name text, address jsonb default null, vat_number text default null, coc_number text default null, iban text default null, bic text default null, logo_attachment_id uuid default null, default_currency text default null, fiscal jsonb default null, is_default boolean default false, registration_scheme text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_legal_entity.tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if nullif(trim(create_legal_entity.code), '') is null or nullif(trim(create_legal_entity.name), '') is null then
    raise exception 'a legal entity needs a code and a name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using create_legal_entity.tenant;
    end if;
  end;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || create_legal_entity.tenant::text, 0));
  if exists (select 1 from "better_supabase"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."code" = trim(create_legal_entity.code)) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  v_default := coalesce(create_legal_entity.is_default, false)
    or not exists (select 1 from "better_supabase"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."is_default");
  if v_default then
    update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = create_legal_entity.tenant and x."is_default";
  end if;
  insert into "better_supabase"."legal_entities" ("tenant_id", "code", "name", "address", "vat_number", "coc_number", "iban", "bic", "logo_attachment_id", "default_currency", "fiscal", "is_default", "registration_scheme")
  values (create_legal_entity.tenant, trim(create_legal_entity.code), trim(create_legal_entity.name), "better_supabase"."legal_entity_address"(create_legal_entity.address),
    nullif(upper(regexp_replace(coalesce(create_legal_entity.vat_number, ''), '[\s.-]', '', 'g')), ''), nullif(trim(create_legal_entity.coc_number), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.iban, ''), '\s', '', 'g')), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.bic, ''), '\s', '', 'g')), ''),
    create_legal_entity.logo_attachment_id, nullif(upper(trim(create_legal_entity.default_currency)), ''),
    "better_supabase"."legal_entity_fiscal"(coalesce(create_legal_entity.fiscal, '{}'::jsonb)), v_default, nullif(trim(create_legal_entity.registration_scheme), ''))
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(v_row."vat_number", v_row."iban", v_row."bic", v_row."coc_number", v_row."registration_scheme");
  perform "better_supabase".emit_event(
    'legal_entity.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'legalEntityId', v_row."id", 'code', v_row."code", 'isDefault', v_row."is_default"),
    'legal-entities/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/legal-entities'
  );
  perform better_supabase.audit_event(
    event_type => 'legal_entity.created',
    category => 'data',
    target_type => 'legal_entity',
    record_id => v_row."id"::text,
    summary => 'created legal entity ' || v_row."code",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'legalEntityId', v_row."id", 'code', v_row."code", 'isDefault', v_row."is_default")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) to authenticated, service_role;

-- Changes the keys present in patch (code, name, address, vat_number,
-- coc_number, iban, bic, registration_scheme, logo_attachment_id,
-- default_currency, fiscal). Only the identifiers in patch are checked, so an
-- older value doesn't block another change.
create or replace function "better_supabase"."update_legal_entity"(legal_entity_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_old "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."legal_entities" x where x."id" = update_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if update_legal_entity.patch is null or jsonb_typeof(update_legal_entity.patch) <> 'object' then
    raise exception 'patch must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using update_legal_entity.legal_entity_id;
    end if;
  end;
  if update_legal_entity.patch ? 'code' and nullif(trim(update_legal_entity.patch ->> 'code'), '') is null then
    raise exception 'code can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'name' and nullif(trim(update_legal_entity.patch ->> 'name'), '') is null then
    raise exception 'name can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'code' and exists (
    select 1 from "better_supabase"."legal_entities" x
    where x."tenant_id" = v_old."tenant_id" and x."code" = trim(update_legal_entity.patch ->> 'code') and x."id" <> v_old."id"
  ) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  update "better_supabase"."legal_entities" x set
    "code" = case when update_legal_entity.patch ? 'code' then trim(update_legal_entity.patch ->> 'code') else x."code" end,
    "name" = case when update_legal_entity.patch ? 'name' then trim(update_legal_entity.patch ->> 'name') else x."name" end,
    "address" = case when update_legal_entity.patch ? 'address' then "better_supabase"."legal_entity_address"(update_legal_entity.patch -> 'address') else x."address" end,
    "vat_number" = case when update_legal_entity.patch ? 'vat_number' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'vat_number', ''), '[\s.-]', '', 'g')), '') else x."vat_number" end,
    "coc_number" = case when update_legal_entity.patch ? 'coc_number' then nullif(trim(update_legal_entity.patch ->> 'coc_number'), '') else x."coc_number" end,
    "iban" = case when update_legal_entity.patch ? 'iban' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'iban', ''), '\s', '', 'g')), '') else x."iban" end,
    "bic" = case when update_legal_entity.patch ? 'bic' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'bic', ''), '\s', '', 'g')), '') else x."bic" end,
    "registration_scheme" = case when update_legal_entity.patch ? 'registration_scheme' then nullif(trim(update_legal_entity.patch ->> 'registration_scheme'), '') else x."registration_scheme" end,
    "logo_attachment_id" = case when update_legal_entity.patch ? 'logo_attachment_id' then nullif(update_legal_entity.patch ->> 'logo_attachment_id', '')::uuid else x."logo_attachment_id" end,
    "default_currency" = case when update_legal_entity.patch ? 'default_currency' then nullif(upper(trim(update_legal_entity.patch ->> 'default_currency')), '') else x."default_currency" end,
    "fiscal" = case when update_legal_entity.patch ? 'fiscal' then "better_supabase"."legal_entity_fiscal"(x."fiscal" || coalesce(update_legal_entity.patch -> 'fiscal', '{}'::jsonb)) else x."fiscal" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(
    case when update_legal_entity.patch ? 'vat_number' then v_row."vat_number" end,
    case when update_legal_entity.patch ? 'iban' then v_row."iban" end,
    case when update_legal_entity.patch ? 'bic' then v_row."bic" end,
    v_row."coc_number",
    case when update_legal_entity.patch ?| array['registration_scheme', 'coc_number'] then v_row."registration_scheme" end);
  perform "better_supabase".emit_event(
    'legal_entity.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'legalEntityId', v_row."id", 'code', v_row."code", 'isDefault', v_row."is_default"),
    'legal-entities/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/legal-entities'
  );
  perform better_supabase.audit_event(
    event_type => 'legal_entity.updated',
    category => 'data',
    target_type => 'legal_entity',
    record_id => v_row."id"::text,
    summary => 'updated legal entity ' || v_row."code",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'legalEntityId', v_row."id", 'code', v_row."code", 'isDefault', v_row."is_default")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) to authenticated, service_role;

-- Makes an active legal entity the organization's default.
create or replace function "better_supabase"."set_default_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_default_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if v_row."archived_at" is not null then
    raise exception 'an archived legal entity can''t be the default' using errcode = '22023', hint = 'LEGAL_ENTITY_ARCHIVED';
  end if;
  update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
    where x."tenant_id" = v_row."tenant_id" and x."is_default" and x."id" <> v_row."id";
  update "better_supabase"."legal_entities" x set "is_default" = true, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event(
    'legal_entity.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'legalEntityId', v_row."id", 'code', v_row."code", 'isDefault', v_row."is_default"),
    'legal-entities/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/legal-entities'
  );
  perform better_supabase.audit_event(
    event_type => 'legal_entity.updated',
    category => 'data',
    target_type => 'legal_entity',
    record_id => v_row."id"::text,
    summary => 'made legal entity ' || v_row."code" || ' the default',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'legalEntityId', v_row."id", 'code', v_row."code", 'isDefault', v_row."is_default")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_default_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."set_default_legal_entity"(uuid) to authenticated, service_role;

-- Archives a legal entity, or restores it. The default can't be archived:
-- make another one the default first.
create or replace function "better_supabase"."set_legal_entity_archived"(legal_entity_id uuid, archived boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_archived.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if coalesce(set_legal_entity_archived.archived, true) and v_row."is_default" then
    raise exception 'make another legal entity the default before archiving this one' using errcode = '22023', hint = 'LEGAL_ENTITY_DEFAULT';
  end if;
  update "better_supabase"."legal_entities" x set
    "archived_at" = case when coalesce(set_legal_entity_archived.archived, true) then coalesce(x."archived_at", now()) else null end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event(
    'legal_entity.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'legalEntityId', v_row."id", 'code', v_row."code", 'isDefault', v_row."is_default"),
    'legal-entities/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/legal-entities'
  );
  perform better_supabase.audit_event(
    event_type => 'legal_entity.updated',
    category => 'data',
    target_type => 'legal_entity',
    record_id => v_row."id"::text,
    summary => case when v_row."archived_at" is null then 'restored legal entity ' else 'archived legal entity ' end || v_row."code",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'legalEntityId', v_row."id", 'code', v_row."code", 'isDefault', v_row."is_default")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = get_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity"(uuid) to authenticated, service_role;

-- The default entity first, then by code. filters is { includeArchived, isDefault,
-- sort, direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749); includeArchived takes true, and archived entities stay out
-- without it.
create or replace function "better_supabase"."list_legal_entities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_legal_entities.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 200), 1), 500);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('isDefault') then
      raise exception 'facet is one of isDefault' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'isDefault' then (x."is_default")::text end) as v
      from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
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
      select 1 from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('code', 'name') then
    raise exception 'sort is one of code, name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."is_default", x."code", x."id") > ((v_after ->> 0)::boolean, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."is_default" asc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."is_default" <= (v_after ->> 0)::boolean
          and (
            (x."is_default" < (v_after ->> 0)::boolean)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" > (v_after ->> 1)::text)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."is_default" desc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."code", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."code" <= (v_after ->> 0)::text
          and (
            (x."code" < (v_after ->> 0)::text)
            or (x."code" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."code" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) to authenticated, service_role;

-- The legal entity a row belongs to: the given one when it is the
-- organization's, otherwise the organization's default. Null means the
-- organization has no legal entity yet, which is how a single-entity
-- organization runs with no configuration. Other modules call this with a
-- legal_entity_id column that may be null.
create or replace function "better_supabase"."legal_entity_of"(tenant uuid, id uuid default null)
returns uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if legal_entity_of.id is not null then
    select x."id" into v_id from "better_supabase"."legal_entities" x
      where x."id" = legal_entity_of.id and x."tenant_id" = legal_entity_of.tenant;
    if v_id is null then
      raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
    end if;
    return v_id;
  end if;
  select x."id" into v_id from "better_supabase"."legal_entities" x
    where x."tenant_id" = legal_entity_of.tenant and x."is_default";
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_of"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."legal_entity_of"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity_settings"(legal_entity_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s."key", s."value"), '{}'::jsonb)
  from "better_supabase"."legal_entity_settings" s
  where s."legal_entity_id" = get_legal_entity_settings.legal_entity_id
$$;
revoke execute on function "better_supabase"."get_legal_entity_settings"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity_settings"(uuid) to authenticated, service_role;

-- Stores one setting of a legal entity. value takes the same envelope as
-- set_organization_setting: { "value": ... }.
create or replace function "better_supabase"."set_legal_entity_setting"(legal_entity_id uuid, key text, value jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_entity_settings" ("tenant_id", "legal_entity_id", "key", "value")
  values (v_tenant, set_legal_entity_setting.legal_entity_id, set_legal_entity_setting.key, coalesce(set_legal_entity_setting.value -> 'value', 'null'::jsonb))
  on conflict ("legal_entity_id", "key") do update
    set "value" = excluded."value", "updated_by" = auth.uid(), "updated_at" = now()
  returning "value" into v_value;
  return v_value;
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."reset_legal_entity_setting"(legal_entity_id uuid, key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = reset_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  delete from "better_supabase"."legal_entity_settings" s
    where s."legal_entity_id" = reset_legal_entity_setting.legal_entity_id and s."key" = reset_legal_entity_setting.key;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) to authenticated, service_role;

-- One setting for a legal entity: its own value, else the organization's
-- value, else { "source": "default", "value": null }, where the caller applies
-- the code default. Without a legal entity the organization's default entity
-- answers. Reads as the caller, so the settings the caller may not read count
-- as unset.
create or replace function "better_supabase"."resolve_setting"(tenant uuid, key text, legal_entity uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entity uuid;
  v_value jsonb;
begin
  v_entity := "better_supabase"."legal_entity_of"(resolve_setting.tenant, resolve_setting.legal_entity);
  if v_entity is not null then
    select s."value" into v_value from "better_supabase"."legal_entity_settings" s
      where s."legal_entity_id" = v_entity and s."key" = resolve_setting.key;
    if found then
      return jsonb_build_object('value', v_value, 'source', 'legal_entity', 'legalEntityId', v_entity);
    end if;
  end if;
  select s."value" into v_value from "better_supabase"."organization_settings" s
    where s."tenant_id" = resolve_setting.tenant and s."key" = resolve_setting.key;
  if found then
    return jsonb_build_object('value', v_value, 'source', 'organization', 'legalEntityId', v_entity);
  end if;
  return jsonb_build_object('value', null, 'source', 'default', 'legalEntityId', v_entity);
end;
$$;
revoke execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."legal_entities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."legal_entity_settings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entity_settings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entity_settings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entity_settings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."legal_entities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."legal_entity_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.legal_entities deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"legal_entity","event_prefix":"legal_entity","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.legal_entity_settings deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"legal_entity_setting","event_prefix":"legal_entity_setting"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block-data legal-entities
-- @bsb-hash sha256:773f444cb0e1d9ea5c00dca78917f80da680b89eca39f1567506cf56d1199705
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- options.on no longer names invoices: numbers are unique per organization
-- again. The keys go back only when no number is used by two legal entities.
do $$
declare
  v_key record;
  v_taken text;
begin
  if to_regclass('"better_supabase"."invoices"') is null or not exists (
    select 1 from pg_attribute where attrelid = '"better_supabase"."invoices"'::regclass and attname = 'legal_entity_id' and not attisdropped
  ) then
    return;
  end if;
  for v_key in
    select ic.relname as index_name, i.indexrelid::regclass::text as index_ref, c.conname,
      (select string_agg(quote_ident(a.attname), ', ' order by k.ord)
       from unnest(i.indkey::int2[]) with ordinality k(attnum, ord)
       join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum where k.attnum > 0) as cols,
      (select string_agg(quote_ident(a.attname) || ' is not null', ' and ' order by k.ord)
       from unnest(i.indkey::int2[]) with ordinality k(attnum, ord)
       join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum where k.attnum > 0) as present
    from pg_index i
    join pg_class ic on ic.oid = i.indexrelid
    left join pg_constraint c on c.conindid = i.indexrelid and c.contype = 'u'
    where i.indrelid = '"better_supabase"."invoices"'::regclass and i.indisunique and not i.indisprimary and i.indpred is null
      and pg_get_expr(i.indexprs, i.indrelid) like '%legal_entity_id%'
      and (select array_agg(a.attname::text) from pg_attribute a where a.attrelid = i.indrelid and a.attnum = any (i.indkey::int2[]))
        && array['number', 'identifier']
  loop
    execute format('select row(%s)::text from "better_supabase"."invoices" where %s group by %s having count(*) > 1 limit 1', v_key.cols, v_key.present, v_key.cols) into v_taken;
    if v_taken is not null then
      raise exception 'can not turn legal entities off for invoices: numbers are held by more than one legal entity (for example %). List them with legal_entities_disable_check while the option is on, renumber one of each pair, then turn the option off', v_taken
        using errcode = '23505', hint = 'LEGAL_ENTITIES_DISABLE_COLLISION';
    end if;
    execute format('drop index %s', v_key.index_ref);
    execute format('create unique index %I on "better_supabase"."invoices" (%s)', v_key.index_name, v_key.cols);
  end loop;
end $$;
do $$
begin
  drop trigger if exists "bsb_invoices_entity_numbers" on "better_supabase"."invoices";
  drop function if exists "better_supabase"."bsb_invoices_entity_numbers"();
end $$;

-- options.on no longer names quotes: numbers are unique per organization
-- again. The keys go back only when no number is used by two legal entities.
do $$
declare
  v_key record;
  v_taken text;
begin
  if to_regclass('"better_supabase"."quotes"') is null or not exists (
    select 1 from pg_attribute where attrelid = '"better_supabase"."quotes"'::regclass and attname = 'legal_entity_id' and not attisdropped
  ) then
    return;
  end if;
  for v_key in
    select ic.relname as index_name, i.indexrelid::regclass::text as index_ref, c.conname,
      (select string_agg(quote_ident(a.attname), ', ' order by k.ord)
       from unnest(i.indkey::int2[]) with ordinality k(attnum, ord)
       join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum where k.attnum > 0) as cols,
      (select string_agg(quote_ident(a.attname) || ' is not null', ' and ' order by k.ord)
       from unnest(i.indkey::int2[]) with ordinality k(attnum, ord)
       join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum where k.attnum > 0) as present
    from pg_index i
    join pg_class ic on ic.oid = i.indexrelid
    left join pg_constraint c on c.conindid = i.indexrelid and c.contype = 'u'
    where i.indrelid = '"better_supabase"."quotes"'::regclass and i.indisunique and not i.indisprimary and i.indpred is null
      and pg_get_expr(i.indexprs, i.indrelid) like '%legal_entity_id%'
      and (select array_agg(a.attname::text) from pg_attribute a where a.attrelid = i.indrelid and a.attnum = any (i.indkey::int2[]))
        && array['number']
  loop
    execute format('select row(%s)::text from "better_supabase"."quotes" where %s group by %s having count(*) > 1 limit 1', v_key.cols, v_key.present, v_key.cols) into v_taken;
    if v_taken is not null then
      raise exception 'can not turn legal entities off for quotes: numbers are held by more than one legal entity (for example %). List them with legal_entities_disable_check while the option is on, renumber one of each pair, then turn the option off', v_taken
        using errcode = '23505', hint = 'LEGAL_ENTITIES_DISABLE_COLLISION';
    end if;
    execute format('drop index %s', v_key.index_ref);
    execute format('create unique index %I on "better_supabase"."quotes" (%s)', v_key.index_name, v_key.cols);
  end loop;
end $$;
do $$
begin
  drop trigger if exists "bsb_quotes_entity_numbers" on "better_supabase"."quotes";
  drop function if exists "better_supabase"."bsb_quotes_entity_numbers"();
end $$;

-- options.on no longer names orders: numbers are unique per organization
-- again. The keys go back only when no number is used by two legal entities.
do $$
declare
  v_key record;
  v_taken text;
begin
  if to_regclass('"better_supabase"."orders"') is null or not exists (
    select 1 from pg_attribute where attrelid = '"better_supabase"."orders"'::regclass and attname = 'legal_entity_id' and not attisdropped
  ) then
    return;
  end if;
  for v_key in
    select ic.relname as index_name, i.indexrelid::regclass::text as index_ref, c.conname,
      (select string_agg(quote_ident(a.attname), ', ' order by k.ord)
       from unnest(i.indkey::int2[]) with ordinality k(attnum, ord)
       join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum where k.attnum > 0) as cols,
      (select string_agg(quote_ident(a.attname) || ' is not null', ' and ' order by k.ord)
       from unnest(i.indkey::int2[]) with ordinality k(attnum, ord)
       join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum where k.attnum > 0) as present
    from pg_index i
    join pg_class ic on ic.oid = i.indexrelid
    left join pg_constraint c on c.conindid = i.indexrelid and c.contype = 'u'
    where i.indrelid = '"better_supabase"."orders"'::regclass and i.indisunique and not i.indisprimary and i.indpred is null
      and pg_get_expr(i.indexprs, i.indrelid) like '%legal_entity_id%'
      and (select array_agg(a.attname::text) from pg_attribute a where a.attrelid = i.indrelid and a.attnum = any (i.indkey::int2[]))
        && array['number', 'invoice_number']
  loop
    execute format('select row(%s)::text from "better_supabase"."orders" where %s group by %s having count(*) > 1 limit 1', v_key.cols, v_key.present, v_key.cols) into v_taken;
    if v_taken is not null then
      raise exception 'can not turn legal entities off for orders: numbers are held by more than one legal entity (for example %). List them with legal_entities_disable_check while the option is on, renumber one of each pair, then turn the option off', v_taken
        using errcode = '23505', hint = 'LEGAL_ENTITIES_DISABLE_COLLISION';
    end if;
    execute format('drop index %s', v_key.index_ref);
    execute format('create unique index %I on "better_supabase"."orders" (%s)', v_key.index_name, v_key.cols);
  end loop;
end $$;
do $$
begin
  drop trigger if exists "bsb_orders_entity_numbers" on "better_supabase"."orders";
  drop function if exists "better_supabase"."bsb_orders_entity_numbers"();
end $$;
do $$
declare
  v_constraint name;
begin
  if to_regclass('"better_supabase"."field_values"') is null then
    return;
  end if;
  for v_constraint in
    select c.conname from pg_constraint c
    where c.conrelid = '"better_supabase"."field_values"'::regclass and c.contype = 'u'
      and (select array_agg(a.attname::text) from pg_attribute a where a.attrelid = c.conrelid and a.attnum = any (c.conkey))
        @> array['tenant_id', 'subject_type', 'subject_id', 'definition_id']
      and cardinality(c.conkey) = 4
  loop
    execute format('alter table "better_supabase"."field_values" drop constraint %I', v_constraint);
  end loop;
end $$;

insert into better_supabase.blocks (name, version, mode)
values ('legal-entities', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block legal-entities@1 managed
-- @bsb-hash sha256:9bd9565952e39b6aa1790846d88700b3c11d4f008afcf39522d04b10d12f5580
-- Several legal entities inside one organization, each with its VAT and chamber numbers, bank account, logo and fiscal settings and one default per organization. Settings resolve from the legal entity to the organization to the code default, and options.on adds a nullable legal_entity_id to invoices, quotes, orders, numbering, accounting, inventory locations and settings; null means the default entity.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Legal entities inside one organization (ADR 0142): their details, the
-- default entity, per-entity settings, and the optional legal_entity_id
-- column on the tables blocks.legal-entities.options.on names.

-- The legal entities of an organization: the companies that issue documents,
-- keep books and pay tax. Contacts, products and members stay shared.
create table "app_private"."legal_entities" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "code" text not null constraint bsb_legal_entities_code_check check ("code" ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,31}$'),
  "name" text not null constraint bsb_legal_entities_name_check check (length("name") >= 1 and length("name") <= 200),
  "address" jsonb not null default '{}'::jsonb constraint bsb_legal_entities_address_check check (jsonb_typeof("address") = 'object'),
  "vat_number" text constraint bsb_legal_entities_vat_number_check check ("vat_number" is null or length("vat_number") >= 1 and length("vat_number") <= 50),
  "coc_number" text constraint bsb_legal_entities_coc_number_check check ("coc_number" is null or length("coc_number") >= 1 and length("coc_number") <= 50),
  "iban" text constraint bsb_legal_entities_iban_check check ("iban" is null or length("iban") >= 1 and length("iban") <= 34),
  "bic" text constraint bsb_legal_entities_bic_check check ("bic" is null or length("bic") >= 1 and length("bic") <= 11),
  -- The ISO/IEC 6523 ICD of coc_number's register, such as 0106 for the Dutch
  -- chamber of commerce: four digits.
  "registration_scheme" text constraint bsb_legal_entities_registration_scheme_check check ("registration_scheme" is null or "registration_scheme" ~ '^[0-9]{4}$'),
  "logo_attachment_id" uuid,
  "default_currency" text constraint bsb_legal_entities_default_currency_check check ("default_currency" is null or "default_currency" ~ '^[A-Z]{3}$'),
  -- { "fiscalYearStartMonth": 1 to 12, "taxPeriod": "monthly" or "quarterly" }.
  "fiscal" jsonb not null default '{"fiscalYearStartMonth": 1, "taxPeriod": "quarterly"}'::jsonb constraint bsb_legal_entities_fiscal_check check (jsonb_typeof("fiscal") = 'object'),
  "is_default" boolean not null default false,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "code"),
  unique ("tenant_id", "id"),
  constraint bsb_legal_entities_check check (not ("is_default" and "archived_at" is not null))
);
-- One default entity per organization.
create unique index "legal_entities_default_idx" on "app_private"."legal_entities" ("tenant_id") where "is_default";
create index "legal_entities_logo_idx" on "app_private"."legal_entities" ("logo_attachment_id") where "logo_attachment_id" is not null;
alter table "app_private"."legal_entities" enable row level security;
revoke all on "app_private"."legal_entities" from public, anon, authenticated;
grant select on "app_private"."legal_entities" to authenticated;
grant all on "app_private"."legal_entities" to service_role;
create policy bsb_legal_entities_read on "app_private"."legal_entities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));

-- Settings that differ per legal entity; resolve_setting falls back to the
-- organization's setting, then to the code default.
create table "app_private"."legal_entity_settings" (
  "tenant_id" uuid not null,
  "legal_entity_id" uuid not null,
  "key" text not null constraint bsb_legal_entity_settings_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "value" jsonb not null,
  "updated_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "updated_at" timestamptz not null default now(),
  primary key ("legal_entity_id", "key"),
  foreign key ("tenant_id", "legal_entity_id") references "app_private"."legal_entities" ("tenant_id", "id") on delete cascade
);
create index "legal_entity_settings_tenant_idx" on "app_private"."legal_entity_settings" ("tenant_id", "legal_entity_id");
create index "legal_entity_settings_updated_by_idx" on "app_private"."legal_entity_settings" ("updated_by") where "updated_by" is not null;
alter table "app_private"."legal_entity_settings" enable row level security;
revoke all on "app_private"."legal_entity_settings" from public, anon, authenticated;
grant select on "app_private"."legal_entity_settings" to authenticated;
grant all on "app_private"."legal_entity_settings" to service_role;
create policy bsb_legal_entity_settings_read on "app_private"."legal_entity_settings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));




-- The address with its country as an ISO 3166-1 alpha-2 code in upper case.
create or replace function "app_private"."legal_entity_address"(address jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_country text;
begin
  if address is null then
    return '{}'::jsonb;
  end if;
  if jsonb_typeof(address) <> 'object' then
    raise exception 'address must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if not address ? 'country' or address -> 'country' = 'null'::jsonb then
    return address;
  end if;
  v_country := upper(btrim(address ->> 'country'));
  if jsonb_typeof(address -> 'country') <> 'string' or v_country !~ '^[A-Z]{2}$' then
    raise exception 'address.country is an ISO 3166-1 alpha-2 code, such as NL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_set(address, '{country}', to_jsonb(v_country));
end;
$$;
revoke execute on function "app_private"."legal_entity_address"(jsonb) from public, anon, authenticated;

-- Checks the identifiers a write set, after the write normalized them: the
-- IBAN's ISO 13616 check digits, the BIC's ISO 9362 form, the VAT number's
-- country prefix and the ISO/IEC 6523 ICD of the registration number.
create or replace function "app_private"."legal_entity_identifiers"(vat_number text, iban text, bic text, coc_number text, registration_scheme text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if iban is not null and not better_supabase.validate_iban(iban) then
    raise exception 'the IBAN''s check digits don''t match (ISO 13616)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if bic is not null and bic !~ '^[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits (ISO 9362)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if vat_number is not null and vat_number !~ '^[A-Z]{2}[0-9A-Z+*]{2,14}$' then
    raise exception 'a VAT number starts with its two-letter country prefix, such as NL or EL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and registration_scheme !~ '^[0-9]{4}$' then
    raise exception 'registration_scheme is a four-digit ISO/IEC 6523 ICD, such as 0106' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and coc_number is null then
    raise exception 'registration_scheme names the register of coc_number, which is empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
end;
$$;
revoke execute on function "app_private"."legal_entity_identifiers"(text, text, text, text, text) from public, anon, authenticated;

-- Checks the fiscal settings and fills the defaults: the first month of the
-- fiscal year (1 to 12) and the tax period (monthly or quarterly).
create or replace function "app_private"."legal_entity_fiscal"(fiscal jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_month text;
  v_period text;
begin
  if legal_entity_fiscal.fiscal is null or jsonb_typeof(legal_entity_fiscal.fiscal) <> 'object' then
    raise exception 'fiscal must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  v_month := coalesce(legal_entity_fiscal.fiscal ->> 'fiscalYearStartMonth', '1');
  v_period := coalesce(legal_entity_fiscal.fiscal ->> 'taxPeriod', 'quarterly');
  if v_month !~ '^[0-9]{1,2}$' or v_month::integer < 1 or v_month::integer > 12 then
    raise exception 'fiscalYearStartMonth must be a month from 1 to 12' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_period not in ('monthly', 'quarterly') then
    raise exception 'taxPeriod must be monthly or quarterly' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_build_object('fiscalYearStartMonth', v_month::integer, 'taxPeriod', v_period);
end;
$$;
revoke execute on function "app_private"."legal_entity_fiscal"(jsonb) from public, anon, authenticated;

-- Creates a legal entity. The first entity of an organization becomes its
-- default, and is_default makes a later one the default instead.

create or replace function "app_private"."create_legal_entity"(tenant uuid, code text, name text, address jsonb default null, vat_number text default null, coc_number text default null, iban text default null, bic text default null, logo_attachment_id uuid default null, default_currency text default null, fiscal jsonb default null, is_default boolean default false, registration_scheme text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."legal_entities"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_legal_entity.tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if nullif(trim(create_legal_entity.code), '') is null or nullif(trim(create_legal_entity.name), '') is null then
    raise exception 'a legal entity needs a code and a name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using create_legal_entity.tenant;
    end if;
  end;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || create_legal_entity.tenant::text, 0));
  if exists (select 1 from "app_private"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."code" = trim(create_legal_entity.code)) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  v_default := coalesce(create_legal_entity.is_default, false)
    or not exists (select 1 from "app_private"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."is_default");
  if v_default then
    update "app_private"."legal_entities" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = create_legal_entity.tenant and x."is_default";
  end if;
  insert into "app_private"."legal_entities" ("tenant_id", "code", "name", "address", "vat_number", "coc_number", "iban", "bic", "logo_attachment_id", "default_currency", "fiscal", "is_default", "registration_scheme")
  values (create_legal_entity.tenant, trim(create_legal_entity.code), trim(create_legal_entity.name), "app_private"."legal_entity_address"(create_legal_entity.address),
    nullif(upper(regexp_replace(coalesce(create_legal_entity.vat_number, ''), '[\s.-]', '', 'g')), ''), nullif(trim(create_legal_entity.coc_number), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.iban, ''), '\s', '', 'g')), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.bic, ''), '\s', '', 'g')), ''),
    create_legal_entity.logo_attachment_id, nullif(upper(trim(create_legal_entity.default_currency)), ''),
    "app_private"."legal_entity_fiscal"(coalesce(create_legal_entity.fiscal, '{}'::jsonb)), v_default, nullif(trim(create_legal_entity.registration_scheme), ''))
  returning * into v_row;
  perform "app_private"."legal_entity_identifiers"(v_row."vat_number", v_row."iban", v_row."bic", v_row."coc_number", v_row."registration_scheme");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) from public, anon;
grant execute on function "app_private"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) to authenticated, service_role;

-- Changes the keys present in patch (code, name, address, vat_number,
-- coc_number, iban, bic, registration_scheme, logo_attachment_id,
-- default_currency, fiscal). Only the identifiers in patch are checked, so an
-- older value doesn't block another change.
create or replace function "app_private"."update_legal_entity"(legal_entity_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."legal_entities"%rowtype;
  v_old "app_private"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "app_private"."legal_entities" x where x."id" = update_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if update_legal_entity.patch is null or jsonb_typeof(update_legal_entity.patch) <> 'object' then
    raise exception 'patch must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using update_legal_entity.legal_entity_id;
    end if;
  end;
  if update_legal_entity.patch ? 'code' and nullif(trim(update_legal_entity.patch ->> 'code'), '') is null then
    raise exception 'code can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'name' and nullif(trim(update_legal_entity.patch ->> 'name'), '') is null then
    raise exception 'name can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'code' and exists (
    select 1 from "app_private"."legal_entities" x
    where x."tenant_id" = v_old."tenant_id" and x."code" = trim(update_legal_entity.patch ->> 'code') and x."id" <> v_old."id"
  ) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  update "app_private"."legal_entities" x set
    "code" = case when update_legal_entity.patch ? 'code' then trim(update_legal_entity.patch ->> 'code') else x."code" end,
    "name" = case when update_legal_entity.patch ? 'name' then trim(update_legal_entity.patch ->> 'name') else x."name" end,
    "address" = case when update_legal_entity.patch ? 'address' then "app_private"."legal_entity_address"(update_legal_entity.patch -> 'address') else x."address" end,
    "vat_number" = case when update_legal_entity.patch ? 'vat_number' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'vat_number', ''), '[\s.-]', '', 'g')), '') else x."vat_number" end,
    "coc_number" = case when update_legal_entity.patch ? 'coc_number' then nullif(trim(update_legal_entity.patch ->> 'coc_number'), '') else x."coc_number" end,
    "iban" = case when update_legal_entity.patch ? 'iban' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'iban', ''), '\s', '', 'g')), '') else x."iban" end,
    "bic" = case when update_legal_entity.patch ? 'bic' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'bic', ''), '\s', '', 'g')), '') else x."bic" end,
    "registration_scheme" = case when update_legal_entity.patch ? 'registration_scheme' then nullif(trim(update_legal_entity.patch ->> 'registration_scheme'), '') else x."registration_scheme" end,
    "logo_attachment_id" = case when update_legal_entity.patch ? 'logo_attachment_id' then nullif(update_legal_entity.patch ->> 'logo_attachment_id', '')::uuid else x."logo_attachment_id" end,
    "default_currency" = case when update_legal_entity.patch ? 'default_currency' then nullif(upper(trim(update_legal_entity.patch ->> 'default_currency')), '') else x."default_currency" end,
    "fiscal" = case when update_legal_entity.patch ? 'fiscal' then "app_private"."legal_entity_fiscal"(x."fiscal" || coalesce(update_legal_entity.patch -> 'fiscal', '{}'::jsonb)) else x."fiscal" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  perform "app_private"."legal_entity_identifiers"(
    case when update_legal_entity.patch ? 'vat_number' then v_row."vat_number" end,
    case when update_legal_entity.patch ? 'iban' then v_row."iban" end,
    case when update_legal_entity.patch ? 'bic' then v_row."bic" end,
    v_row."coc_number",
    case when update_legal_entity.patch ?| array['registration_scheme', 'coc_number'] then v_row."registration_scheme" end);
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."update_legal_entity"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."update_legal_entity"(uuid, jsonb) to authenticated, service_role;

-- Makes an active legal entity the organization's default.
create or replace function "app_private"."set_default_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."legal_entities" x where x."id" = set_default_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if v_row."archived_at" is not null then
    raise exception 'an archived legal entity can''t be the default' using errcode = '22023', hint = 'LEGAL_ENTITY_ARCHIVED';
  end if;
  update "app_private"."legal_entities" x set "is_default" = false, "updated_at" = now()
    where x."tenant_id" = v_row."tenant_id" and x."is_default" and x."id" <> v_row."id";
  update "app_private"."legal_entities" x set "is_default" = true, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."set_default_legal_entity"(uuid) from public, anon;
grant execute on function "app_private"."set_default_legal_entity"(uuid) to authenticated, service_role;

-- Archives a legal entity, or restores it. The default can't be archived:
-- make another one the default first.
create or replace function "app_private"."set_legal_entity_archived"(legal_entity_id uuid, archived boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."legal_entities" x where x."id" = set_legal_entity_archived.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if coalesce(set_legal_entity_archived.archived, true) and v_row."is_default" then
    raise exception 'make another legal entity the default before archiving this one' using errcode = '22023', hint = 'LEGAL_ENTITY_DEFAULT';
  end if;
  update "app_private"."legal_entities" x set
    "archived_at" = case when coalesce(set_legal_entity_archived.archived, true) then coalesce(x."archived_at", now()) else null end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."set_legal_entity_archived"(uuid, boolean) from public, anon;
grant execute on function "app_private"."set_legal_entity_archived"(uuid, boolean) to authenticated, service_role;

create or replace function "app_private"."get_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."legal_entities"%rowtype;
begin
  select * into v_row from "app_private"."legal_entities" x where x."id" = get_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_legal_entity"(uuid) from public, anon;
grant execute on function "app_private"."get_legal_entity"(uuid) to authenticated, service_role;

-- The default entity first, then by code. filters is { includeArchived, isDefault,
-- sort, direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749); includeArchived takes true, and archived entities stay out
-- without it.
create or replace function "app_private"."list_legal_entities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_legal_entities.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 200), 1), 500);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('isDefault') then
      raise exception 'facet is one of isDefault' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'isDefault' then (x."is_default")::text end) as v
      from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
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
      select 1 from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('code', 'name') then
    raise exception 'sort is one of code, name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."is_default", x."code", x."id") > ((v_after ->> 0)::boolean, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."is_default" asc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."is_default" <= (v_after ->> 0)::boolean
          and (
            (x."is_default" < (v_after ->> 0)::boolean)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" > (v_after ->> 1)::text)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."is_default" desc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."code", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."code" <= (v_after ->> 0)::text
          and (
            (x."code" < (v_after ->> 0)::text)
            or (x."code" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."code" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_legal_entities"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_legal_entities"(uuid, jsonb) to authenticated, service_role;

-- The legal entity a row belongs to: the given one when it is the
-- organization's, otherwise the organization's default. Null means the
-- organization has no legal entity yet, which is how a single-entity
-- organization runs with no configuration. Other modules call this with a
-- legal_entity_id column that may be null.
create or replace function "app_private"."legal_entity_of"(tenant uuid, id uuid default null)
returns uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if legal_entity_of.id is not null then
    select x."id" into v_id from "app_private"."legal_entities" x
      where x."id" = legal_entity_of.id and x."tenant_id" = legal_entity_of.tenant;
    if v_id is null then
      raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
    end if;
    return v_id;
  end if;
  select x."id" into v_id from "app_private"."legal_entities" x
    where x."tenant_id" = legal_entity_of.tenant and x."is_default";
  return v_id;
end;
$$;
revoke execute on function "app_private"."legal_entity_of"(uuid, uuid) from public, anon;
grant execute on function "app_private"."legal_entity_of"(uuid, uuid) to authenticated, service_role;

create or replace function "app_private"."get_legal_entity_settings"(legal_entity_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s."key", s."value"), '{}'::jsonb)
  from "app_private"."legal_entity_settings" s
  where s."legal_entity_id" = get_legal_entity_settings.legal_entity_id
$$;
revoke execute on function "app_private"."get_legal_entity_settings"(uuid) from public, anon;
grant execute on function "app_private"."get_legal_entity_settings"(uuid) to authenticated, service_role;

-- Stores one setting of a legal entity. value takes the same envelope as
-- set_organization_setting: { "value": ... }.
create or replace function "app_private"."set_legal_entity_setting"(legal_entity_id uuid, key text, value jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "app_private"."legal_entities" x where x."id" = set_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  insert into "app_private"."legal_entity_settings" ("tenant_id", "legal_entity_id", "key", "value")
  values (v_tenant, set_legal_entity_setting.legal_entity_id, set_legal_entity_setting.key, coalesce(set_legal_entity_setting.value -> 'value', 'null'::jsonb))
  on conflict ("legal_entity_id", "key") do update
    set "value" = excluded."value", "updated_by" = auth.uid(), "updated_at" = now()
  returning "value" into v_value;
  return v_value;
end;
$$;
revoke execute on function "app_private"."set_legal_entity_setting"(uuid, text, jsonb) from public, anon;
grant execute on function "app_private"."set_legal_entity_setting"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "app_private"."reset_legal_entity_setting"(legal_entity_id uuid, key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "app_private"."legal_entities" x where x."id" = reset_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  delete from "app_private"."legal_entity_settings" s
    where s."legal_entity_id" = reset_legal_entity_setting.legal_entity_id and s."key" = reset_legal_entity_setting.key;
  return found;
end;
$$;
revoke execute on function "app_private"."reset_legal_entity_setting"(uuid, text) from public, anon;
grant execute on function "app_private"."reset_legal_entity_setting"(uuid, text) to authenticated, service_role;

-- One setting for a legal entity: its own value, else the organization's
-- value, else { "source": "default", "value": null }, where the caller applies
-- the code default. Without a legal entity the organization's default entity
-- answers. Reads as the caller, so the settings the caller may not read count
-- as unset.
create or replace function "app_private"."resolve_setting"(tenant uuid, key text, legal_entity uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entity uuid;
  v_value jsonb;
begin
  v_entity := "app_private"."legal_entity_of"(resolve_setting.tenant, resolve_setting.legal_entity);
  if v_entity is not null then
    select s."value" into v_value from "app_private"."legal_entity_settings" s
      where s."legal_entity_id" = v_entity and s."key" = resolve_setting.key;
    if found then
      return jsonb_build_object('value', v_value, 'source', 'legal_entity', 'legalEntityId', v_entity);
    end if;
  end if;
  select s."value" into v_value from "better_supabase"."organization_settings" s
    where s."tenant_id" = resolve_setting.tenant and s."key" = resolve_setting.key;
  if found then
    return jsonb_build_object('value', v_value, 'source', 'organization', 'legalEntityId', v_entity);
  end if;
  return jsonb_build_object('value', null, 'source', 'default', 'legalEntityId', v_entity);
end;
$$;
revoke execute on function "app_private"."resolve_setting"(uuid, text, uuid) from public, anon;
grant execute on function "app_private"."resolve_setting"(uuid, text, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."legal_entities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."legal_entities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."legal_entities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."legal_entities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."legal_entity_settings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."legal_entity_settings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."legal_entity_settings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."legal_entity_settings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."legal_entities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."legal_entity_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block-data legal-entities
-- @bsb-hash sha256:2f562e0fc37b73534d82eec86c0b9b2fbd8131c55be9ab68dee46882609313a6
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('legal-entities', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block legal-entities@1 managed
-- @bsb-hash sha256:553348c3dd677ed4e260c7ad604bb5dd447cf21515b7cf6e792f417e54bedd9d
-- Several legal entities inside one organization, each with its VAT and chamber numbers, bank account, logo and fiscal settings and one default per organization. Settings resolve from the legal entity to the organization to the code default, and options.on adds a nullable legal_entity_id to invoices, quotes, orders, numbering, accounting, inventory locations and settings; null means the default entity.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Legal entities inside one organization (ADR 0142): their details, the
-- default entity, per-entity settings, and the optional legal_entity_id
-- column on the tables blocks.legal-entities.options.on names.

-- The legal entities of an organization: the companies that issue documents,
-- keep books and pay tax. Contacts, products and members stay shared.
create table "better_supabase"."legal_entities" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "code" text not null constraint bsb_legal_entities_code_check check ("code" ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,31}$'),
  "name" text not null constraint bsb_legal_entities_name_check check (length("name") >= 1 and length("name") <= 200),
  "address" jsonb not null default '{}'::jsonb constraint bsb_legal_entities_address_check check (jsonb_typeof("address") = 'object'),
  "vat_number" text constraint bsb_legal_entities_vat_number_check check ("vat_number" is null or length("vat_number") >= 1 and length("vat_number") <= 50),
  "coc_number" text constraint bsb_legal_entities_coc_number_check check ("coc_number" is null or length("coc_number") >= 1 and length("coc_number") <= 50),
  "iban" text constraint bsb_legal_entities_iban_check check ("iban" is null or length("iban") >= 1 and length("iban") <= 34),
  "bic" text constraint bsb_legal_entities_bic_check check ("bic" is null or length("bic") >= 1 and length("bic") <= 11),
  -- The ISO/IEC 6523 ICD of coc_number's register, such as 0106 for the Dutch
  -- chamber of commerce: four digits.
  "registration_scheme" text constraint bsb_legal_entities_registration_scheme_check check ("registration_scheme" is null or "registration_scheme" ~ '^[0-9]{4}$'),
  "logo_attachment_id" uuid,
  "default_currency" text constraint bsb_legal_entities_default_currency_check check ("default_currency" is null or "default_currency" ~ '^[A-Z]{3}$'),
  -- { "fiscalYearStartMonth": 1 to 12, "taxPeriod": "monthly" or "quarterly" }.
  "fiscal" jsonb not null default '{"fiscalYearStartMonth": 1, "taxPeriod": "quarterly"}'::jsonb constraint bsb_legal_entities_fiscal_check check (jsonb_typeof("fiscal") = 'object'),
  "is_default" boolean not null default false,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "code"),
  unique ("tenant_id", "id"),
  constraint bsb_legal_entities_check check (not ("is_default" and "archived_at" is not null))
);
-- One default entity per organization.
create unique index "legal_entities_default_idx" on "better_supabase"."legal_entities" ("tenant_id") where "is_default";
create index "legal_entities_logo_idx" on "better_supabase"."legal_entities" ("logo_attachment_id") where "logo_attachment_id" is not null;
alter table "better_supabase"."legal_entities" enable row level security;
revoke all on "better_supabase"."legal_entities" from public, anon, authenticated;
grant select on "better_supabase"."legal_entities" to authenticated;
grant all on "better_supabase"."legal_entities" to service_role;
create policy bsb_legal_entities_read on "better_supabase"."legal_entities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));

-- Settings that differ per legal entity; resolve_setting falls back to the
-- organization's setting, then to the code default.
create table "better_supabase"."legal_entity_settings" (
  "tenant_id" uuid not null,
  "legal_entity_id" uuid not null,
  "key" text not null constraint bsb_legal_entity_settings_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "value" jsonb not null,
  "updated_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "updated_at" timestamptz not null default now(),
  primary key ("legal_entity_id", "key"),
  foreign key ("tenant_id", "legal_entity_id") references "better_supabase"."legal_entities" ("tenant_id", "id") on delete cascade
);
create index "legal_entity_settings_tenant_idx" on "better_supabase"."legal_entity_settings" ("tenant_id", "legal_entity_id");
create index "legal_entity_settings_updated_by_idx" on "better_supabase"."legal_entity_settings" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."legal_entity_settings" enable row level security;
revoke all on "better_supabase"."legal_entity_settings" from public, anon, authenticated;
grant select on "better_supabase"."legal_entity_settings" to authenticated;
grant all on "better_supabase"."legal_entity_settings" to service_role;
create policy bsb_legal_entity_settings_read on "better_supabase"."legal_entity_settings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));




-- The address with its country as an ISO 3166-1 alpha-2 code in upper case.
create or replace function "better_supabase"."legal_entity_address"(address jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_country text;
begin
  if address is null then
    return '{}'::jsonb;
  end if;
  if jsonb_typeof(address) <> 'object' then
    raise exception 'address must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if not address ? 'country' or address -> 'country' = 'null'::jsonb then
    return address;
  end if;
  v_country := upper(btrim(address ->> 'country'));
  if jsonb_typeof(address -> 'country') <> 'string' or v_country !~ '^[A-Z]{2}$' then
    raise exception 'address.country is an ISO 3166-1 alpha-2 code, such as NL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_set(address, '{country}', to_jsonb(v_country));
end;
$$;
revoke execute on function "better_supabase"."legal_entity_address"(jsonb) from public, anon, authenticated;

-- Checks the identifiers a write set, after the write normalized them: the
-- IBAN's ISO 13616 check digits, the BIC's ISO 9362 form, the VAT number's
-- country prefix and the ISO/IEC 6523 ICD of the registration number.
create or replace function "better_supabase"."legal_entity_identifiers"(vat_number text, iban text, bic text, coc_number text, registration_scheme text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if iban is not null and not better_supabase.validate_iban(iban) then
    raise exception 'the IBAN''s check digits don''t match (ISO 13616)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if bic is not null and bic !~ '^[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits (ISO 9362)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if vat_number is not null and vat_number !~ '^[A-Z]{2}[0-9A-Z+*]{2,14}$' then
    raise exception 'a VAT number starts with its two-letter country prefix, such as NL or EL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and registration_scheme !~ '^[0-9]{4}$' then
    raise exception 'registration_scheme is a four-digit ISO/IEC 6523 ICD, such as 0106' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and coc_number is null then
    raise exception 'registration_scheme names the register of coc_number, which is empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_identifiers"(text, text, text, text, text) from public, anon, authenticated;

-- Checks the fiscal settings and fills the defaults: the first month of the
-- fiscal year (1 to 12) and the tax period (monthly or quarterly).
create or replace function "better_supabase"."legal_entity_fiscal"(fiscal jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_month text;
  v_period text;
begin
  if legal_entity_fiscal.fiscal is null or jsonb_typeof(legal_entity_fiscal.fiscal) <> 'object' then
    raise exception 'fiscal must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  v_month := coalesce(legal_entity_fiscal.fiscal ->> 'fiscalYearStartMonth', '1');
  v_period := coalesce(legal_entity_fiscal.fiscal ->> 'taxPeriod', 'quarterly');
  if v_month !~ '^[0-9]{1,2}$' or v_month::integer < 1 or v_month::integer > 12 then
    raise exception 'fiscalYearStartMonth must be a month from 1 to 12' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_period not in ('monthly', 'quarterly') then
    raise exception 'taxPeriod must be monthly or quarterly' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_build_object('fiscalYearStartMonth', v_month::integer, 'taxPeriod', v_period);
end;
$$;
revoke execute on function "better_supabase"."legal_entity_fiscal"(jsonb) from public, anon, authenticated;

-- Creates a legal entity. The first entity of an organization becomes its
-- default, and is_default makes a later one the default instead.

create or replace function "better_supabase"."create_legal_entity"(tenant uuid, code text, name text, address jsonb default null, vat_number text default null, coc_number text default null, iban text default null, bic text default null, logo_attachment_id uuid default null, default_currency text default null, fiscal jsonb default null, is_default boolean default false, registration_scheme text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_legal_entity.tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if nullif(trim(create_legal_entity.code), '') is null or nullif(trim(create_legal_entity.name), '') is null then
    raise exception 'a legal entity needs a code and a name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using create_legal_entity.tenant;
    end if;
  end;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || create_legal_entity.tenant::text, 0));
  if exists (select 1 from "better_supabase"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."code" = trim(create_legal_entity.code)) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  v_default := coalesce(create_legal_entity.is_default, false)
    or not exists (select 1 from "better_supabase"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."is_default");
  if v_default then
    update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = create_legal_entity.tenant and x."is_default";
  end if;
  insert into "better_supabase"."legal_entities" ("tenant_id", "code", "name", "address", "vat_number", "coc_number", "iban", "bic", "logo_attachment_id", "default_currency", "fiscal", "is_default", "registration_scheme")
  values (create_legal_entity.tenant, trim(create_legal_entity.code), trim(create_legal_entity.name), "better_supabase"."legal_entity_address"(create_legal_entity.address),
    nullif(upper(regexp_replace(coalesce(create_legal_entity.vat_number, ''), '[\s.-]', '', 'g')), ''), nullif(trim(create_legal_entity.coc_number), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.iban, ''), '\s', '', 'g')), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.bic, ''), '\s', '', 'g')), ''),
    create_legal_entity.logo_attachment_id, nullif(upper(trim(create_legal_entity.default_currency)), ''),
    "better_supabase"."legal_entity_fiscal"(coalesce(create_legal_entity.fiscal, '{}'::jsonb)), v_default, nullif(trim(create_legal_entity.registration_scheme), ''))
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(v_row."vat_number", v_row."iban", v_row."bic", v_row."coc_number", v_row."registration_scheme");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) to authenticated, service_role;

-- Changes the keys present in patch (code, name, address, vat_number,
-- coc_number, iban, bic, registration_scheme, logo_attachment_id,
-- default_currency, fiscal). Only the identifiers in patch are checked, so an
-- older value doesn't block another change.
create or replace function "better_supabase"."update_legal_entity"(legal_entity_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_old "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."legal_entities" x where x."id" = update_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if update_legal_entity.patch is null or jsonb_typeof(update_legal_entity.patch) <> 'object' then
    raise exception 'patch must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using update_legal_entity.legal_entity_id;
    end if;
  end;
  if update_legal_entity.patch ? 'code' and nullif(trim(update_legal_entity.patch ->> 'code'), '') is null then
    raise exception 'code can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'name' and nullif(trim(update_legal_entity.patch ->> 'name'), '') is null then
    raise exception 'name can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'code' and exists (
    select 1 from "better_supabase"."legal_entities" x
    where x."tenant_id" = v_old."tenant_id" and x."code" = trim(update_legal_entity.patch ->> 'code') and x."id" <> v_old."id"
  ) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  update "better_supabase"."legal_entities" x set
    "code" = case when update_legal_entity.patch ? 'code' then trim(update_legal_entity.patch ->> 'code') else x."code" end,
    "name" = case when update_legal_entity.patch ? 'name' then trim(update_legal_entity.patch ->> 'name') else x."name" end,
    "address" = case when update_legal_entity.patch ? 'address' then "better_supabase"."legal_entity_address"(update_legal_entity.patch -> 'address') else x."address" end,
    "vat_number" = case when update_legal_entity.patch ? 'vat_number' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'vat_number', ''), '[\s.-]', '', 'g')), '') else x."vat_number" end,
    "coc_number" = case when update_legal_entity.patch ? 'coc_number' then nullif(trim(update_legal_entity.patch ->> 'coc_number'), '') else x."coc_number" end,
    "iban" = case when update_legal_entity.patch ? 'iban' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'iban', ''), '\s', '', 'g')), '') else x."iban" end,
    "bic" = case when update_legal_entity.patch ? 'bic' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'bic', ''), '\s', '', 'g')), '') else x."bic" end,
    "registration_scheme" = case when update_legal_entity.patch ? 'registration_scheme' then nullif(trim(update_legal_entity.patch ->> 'registration_scheme'), '') else x."registration_scheme" end,
    "logo_attachment_id" = case when update_legal_entity.patch ? 'logo_attachment_id' then nullif(update_legal_entity.patch ->> 'logo_attachment_id', '')::uuid else x."logo_attachment_id" end,
    "default_currency" = case when update_legal_entity.patch ? 'default_currency' then nullif(upper(trim(update_legal_entity.patch ->> 'default_currency')), '') else x."default_currency" end,
    "fiscal" = case when update_legal_entity.patch ? 'fiscal' then "better_supabase"."legal_entity_fiscal"(x."fiscal" || coalesce(update_legal_entity.patch -> 'fiscal', '{}'::jsonb)) else x."fiscal" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(
    case when update_legal_entity.patch ? 'vat_number' then v_row."vat_number" end,
    case when update_legal_entity.patch ? 'iban' then v_row."iban" end,
    case when update_legal_entity.patch ? 'bic' then v_row."bic" end,
    v_row."coc_number",
    case when update_legal_entity.patch ?| array['registration_scheme', 'coc_number'] then v_row."registration_scheme" end);
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) to authenticated, service_role;

-- Makes an active legal entity the organization's default.
create or replace function "better_supabase"."set_default_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_default_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if v_row."archived_at" is not null then
    raise exception 'an archived legal entity can''t be the default' using errcode = '22023', hint = 'LEGAL_ENTITY_ARCHIVED';
  end if;
  update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
    where x."tenant_id" = v_row."tenant_id" and x."is_default" and x."id" <> v_row."id";
  update "better_supabase"."legal_entities" x set "is_default" = true, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_default_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."set_default_legal_entity"(uuid) to authenticated, service_role;

-- Archives a legal entity, or restores it. The default can't be archived:
-- make another one the default first.
create or replace function "better_supabase"."set_legal_entity_archived"(legal_entity_id uuid, archived boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_archived.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if coalesce(set_legal_entity_archived.archived, true) and v_row."is_default" then
    raise exception 'make another legal entity the default before archiving this one' using errcode = '22023', hint = 'LEGAL_ENTITY_DEFAULT';
  end if;
  update "better_supabase"."legal_entities" x set
    "archived_at" = case when coalesce(set_legal_entity_archived.archived, true) then coalesce(x."archived_at", now()) else null end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = get_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity"(uuid) to authenticated, service_role;

-- The default entity first, then by code. filters is { includeArchived, isDefault,
-- sort, direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749); includeArchived takes true, and archived entities stay out
-- without it.
create or replace function "better_supabase"."list_legal_entities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_legal_entities.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 200), 1), 500);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('isDefault') then
      raise exception 'facet is one of isDefault' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'isDefault' then (x."is_default")::text end) as v
      from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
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
      select 1 from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('code', 'name') then
    raise exception 'sort is one of code, name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."is_default", x."code", x."id") > ((v_after ->> 0)::boolean, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."is_default" asc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."is_default" <= (v_after ->> 0)::boolean
          and (
            (x."is_default" < (v_after ->> 0)::boolean)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" > (v_after ->> 1)::text)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."is_default" desc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."code", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."code" <= (v_after ->> 0)::text
          and (
            (x."code" < (v_after ->> 0)::text)
            or (x."code" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."code" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) to authenticated, service_role;

-- The legal entity a row belongs to: the given one when it is the
-- organization's, otherwise the organization's default. Null means the
-- organization has no legal entity yet, which is how a single-entity
-- organization runs with no configuration. Other modules call this with a
-- legal_entity_id column that may be null.
create or replace function "better_supabase"."legal_entity_of"(tenant uuid, id uuid default null)
returns uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if legal_entity_of.id is not null then
    select x."id" into v_id from "better_supabase"."legal_entities" x
      where x."id" = legal_entity_of.id and x."tenant_id" = legal_entity_of.tenant;
    if v_id is null then
      raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
    end if;
    return v_id;
  end if;
  select x."id" into v_id from "better_supabase"."legal_entities" x
    where x."tenant_id" = legal_entity_of.tenant and x."is_default";
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_of"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."legal_entity_of"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity_settings"(legal_entity_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s."key", s."value"), '{}'::jsonb)
  from "better_supabase"."legal_entity_settings" s
  where s."legal_entity_id" = get_legal_entity_settings.legal_entity_id
$$;
revoke execute on function "better_supabase"."get_legal_entity_settings"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity_settings"(uuid) to authenticated, service_role;

-- Stores one setting of a legal entity. value takes the same envelope as
-- set_organization_setting: { "value": ... }.
create or replace function "better_supabase"."set_legal_entity_setting"(legal_entity_id uuid, key text, value jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_entity_settings" ("tenant_id", "legal_entity_id", "key", "value")
  values (v_tenant, set_legal_entity_setting.legal_entity_id, set_legal_entity_setting.key, coalesce(set_legal_entity_setting.value -> 'value', 'null'::jsonb))
  on conflict ("legal_entity_id", "key") do update
    set "value" = excluded."value", "updated_by" = auth.uid(), "updated_at" = now()
  returning "value" into v_value;
  return v_value;
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."reset_legal_entity_setting"(legal_entity_id uuid, key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = reset_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  delete from "better_supabase"."legal_entity_settings" s
    where s."legal_entity_id" = reset_legal_entity_setting.legal_entity_id and s."key" = reset_legal_entity_setting.key;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) to authenticated, service_role;

-- One setting for a legal entity: its own value, else the organization's
-- value, else { "source": "default", "value": null }, where the caller applies
-- the code default. Without a legal entity the organization's default entity
-- answers. Reads as the caller, so the settings the caller may not read count
-- as unset.
create or replace function "better_supabase"."resolve_setting"(tenant uuid, key text, legal_entity uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entity uuid;
  v_value jsonb;
begin
  v_entity := "better_supabase"."legal_entity_of"(resolve_setting.tenant, resolve_setting.legal_entity);
  if v_entity is not null then
    select s."value" into v_value from "better_supabase"."legal_entity_settings" s
      where s."legal_entity_id" = v_entity and s."key" = resolve_setting.key;
    if found then
      return jsonb_build_object('value', v_value, 'source', 'legal_entity', 'legalEntityId', v_entity);
    end if;
  end if;
  select s."value" into v_value from "better_supabase"."organization_settings" s
    where s."tenant_id" = resolve_setting.tenant and s."key" = resolve_setting.key;
  if found then
    return jsonb_build_object('value', v_value, 'source', 'organization', 'legalEntityId', v_entity);
  end if;
  return jsonb_build_object('value', null, 'source', 'default', 'legalEntityId', v_entity);
end;
$$;
revoke execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."legal_entities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."legal_entity_settings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entity_settings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entity_settings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entity_settings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."legal_entities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."legal_entity_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.legal-entities.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_legal_entity"(tenant uuid, code text, name text, address jsonb default null, vat_number text default null, coc_number text default null, iban text default null, bic text default null, logo_attachment_id uuid default null, default_currency text default null, fiscal jsonb default null, is_default boolean default false, registration_scheme text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_legal_entity"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13) $$;
revoke execute on function "api"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) from public, anon;
grant execute on function "api"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) to authenticated, service_role;

create or replace function "api"."update_legal_entity"(legal_entity_id uuid, patch jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_legal_entity"($1, $2) $$;
revoke execute on function "api"."update_legal_entity"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_legal_entity"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."set_default_legal_entity"(legal_entity_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_default_legal_entity"($1) $$;
revoke execute on function "api"."set_default_legal_entity"(uuid) from public, anon;
grant execute on function "api"."set_default_legal_entity"(uuid) to authenticated, service_role;

create or replace function "api"."set_legal_entity_archived"(legal_entity_id uuid, archived boolean default true)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_legal_entity_archived"($1, $2) $$;
revoke execute on function "api"."set_legal_entity_archived"(uuid, boolean) from public, anon;
grant execute on function "api"."set_legal_entity_archived"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."get_legal_entity"(legal_entity_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_legal_entity"($1) $$;
revoke execute on function "api"."get_legal_entity"(uuid) from public, anon;
grant execute on function "api"."get_legal_entity"(uuid) to authenticated, service_role;

create or replace function "api"."list_legal_entities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_legal_entities"($1, $2) $$;
revoke execute on function "api"."list_legal_entities"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_legal_entities"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."legal_entity_of"(tenant uuid, id uuid default null)
returns uuid
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."legal_entity_of"($1, $2) $$;
revoke execute on function "api"."legal_entity_of"(uuid, uuid) from public, anon;
grant execute on function "api"."legal_entity_of"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."get_legal_entity_settings"(legal_entity_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_legal_entity_settings"($1) $$;
revoke execute on function "api"."get_legal_entity_settings"(uuid) from public, anon;
grant execute on function "api"."get_legal_entity_settings"(uuid) to authenticated, service_role;

create or replace function "api"."set_legal_entity_setting"(legal_entity_id uuid, key text, value jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_legal_entity_setting"($1, $2, $3) $$;
revoke execute on function "api"."set_legal_entity_setting"(uuid, text, jsonb) from public, anon;
grant execute on function "api"."set_legal_entity_setting"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."reset_legal_entity_setting"(legal_entity_id uuid, key text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reset_legal_entity_setting"($1, $2) $$;
revoke execute on function "api"."reset_legal_entity_setting"(uuid, text) from public, anon;
grant execute on function "api"."reset_legal_entity_setting"(uuid, text) to authenticated, service_role;

create or replace function "api"."resolve_setting"(tenant uuid, key text, legal_entity uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."resolve_setting"($1, $2, $3) $$;
revoke execute on function "api"."resolve_setting"(uuid, text, uuid) from public, anon;
grant execute on function "api"."resolve_setting"(uuid, text, uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block-data legal-entities
-- @bsb-hash sha256:2f562e0fc37b73534d82eec86c0b9b2fbd8131c55be9ab68dee46882609313a6
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('legal-entities', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block legal-entities@1 managed
-- @bsb-hash sha256:0a40f445aee0a31a38a593430cd92568cf1b09d22a62fdf4633689cec1729b89
-- Several legal entities inside one organization, each with its VAT and chamber numbers, bank account, logo and fiscal settings and one default per organization. Settings resolve from the legal entity to the organization to the code default, and options.on adds a nullable legal_entity_id to invoices, quotes, orders, numbering, accounting, inventory locations and settings; null means the default entity.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Legal entities inside one organization (ADR 0142): their details, the
-- default entity, per-entity settings, and the optional legal_entity_id
-- column on the tables blocks.legal-entities.options.on names.

-- The legal entities of an organization: the companies that issue documents,
-- keep books and pay tax. Contacts, products and members stay shared.
-- better_supabase.legal_entities is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."legal_entities" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."legal_entities" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."legal_entities" add column if not exists "code" text constraint bsb_legal_entities_code_check check ("code" ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,31}$');
alter table "better_supabase"."legal_entities" add column if not exists "name" text constraint bsb_legal_entities_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."legal_entities" add column if not exists "address" jsonb not null default '{}'::jsonb constraint bsb_legal_entities_address_check check (jsonb_typeof("address") = 'object');
alter table "better_supabase"."legal_entities" add column if not exists "vat_number" text constraint bsb_legal_entities_vat_number_check check ("vat_number" is null or length("vat_number") >= 1 and length("vat_number") <= 50);
alter table "better_supabase"."legal_entities" add column if not exists "coc_number" text constraint bsb_legal_entities_coc_number_check check ("coc_number" is null or length("coc_number") >= 1 and length("coc_number") <= 50);
alter table "better_supabase"."legal_entities" add column if not exists "iban" text constraint bsb_legal_entities_iban_check check ("iban" is null or length("iban") >= 1 and length("iban") <= 34);
alter table "better_supabase"."legal_entities" add column if not exists "bic" text constraint bsb_legal_entities_bic_check check ("bic" is null or length("bic") >= 1 and length("bic") <= 11);
alter table "better_supabase"."legal_entities" add column if not exists "registration_scheme" text constraint bsb_legal_entities_registration_scheme_check check ("registration_scheme" is null or "registration_scheme" ~ '^[0-9]{4}$');
alter table "better_supabase"."legal_entities" add column if not exists "logo_attachment_id" uuid;
alter table "better_supabase"."legal_entities" add column if not exists "default_currency" text constraint bsb_legal_entities_default_currency_check check ("default_currency" is null or "default_currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."legal_entities" add column if not exists "fiscal" jsonb not null default '{"fiscalYearStartMonth": 1, "taxPeriod": "quarterly"}'::jsonb constraint bsb_legal_entities_fiscal_check check (jsonb_typeof("fiscal") = 'object');
alter table "better_supabase"."legal_entities" add column if not exists "is_default" boolean not null default false;
alter table "better_supabase"."legal_entities" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."legal_entities" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."legal_entities" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "legal_entities_id_idx" on "better_supabase"."legal_entities" ("id");
-- One default entity per organization.
create unique index if not exists "legal_entities_default_idx" on "better_supabase"."legal_entities" ("tenant_id") where "is_default";
create index if not exists "legal_entities_logo_idx" on "better_supabase"."legal_entities" ("logo_attachment_id") where "logo_attachment_id" is not null;
alter table "better_supabase"."legal_entities" enable row level security;
grant select on "better_supabase"."legal_entities" to authenticated;
grant all on "better_supabase"."legal_entities" to service_role;
create policy bsb_legal_entities_read on "better_supabase"."legal_entities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));

-- Settings that differ per legal entity; resolve_setting falls back to the
-- organization's setting, then to the code default.
-- better_supabase.legal_entity_settings is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."legal_entity_settings" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."legal_entity_settings" add column if not exists "legal_entity_id" uuid;
alter table "better_supabase"."legal_entity_settings" add column if not exists "key" text constraint bsb_legal_entity_settings_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$');
alter table "better_supabase"."legal_entity_settings" add column if not exists "value" jsonb;
alter table "better_supabase"."legal_entity_settings" add column if not exists "updated_by" uuid references auth.users (id) on delete set null default auth.uid();
alter table "better_supabase"."legal_entity_settings" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "legal_entity_settings_tenant_idx" on "better_supabase"."legal_entity_settings" ("tenant_id", "legal_entity_id");
create unique index if not exists "legal_entity_settings_key_idx" on "better_supabase"."legal_entity_settings" ("legal_entity_id", "key");
create index if not exists "legal_entity_settings_updated_by_idx" on "better_supabase"."legal_entity_settings" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."legal_entity_settings" enable row level security;
grant select on "better_supabase"."legal_entity_settings" to authenticated;
grant all on "better_supabase"."legal_entity_settings" to service_role;
create policy bsb_legal_entity_settings_read on "better_supabase"."legal_entity_settings"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));




-- The address with its country as an ISO 3166-1 alpha-2 code in upper case.
create or replace function "better_supabase"."legal_entity_address"(address jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_country text;
begin
  if address is null then
    return '{}'::jsonb;
  end if;
  if jsonb_typeof(address) <> 'object' then
    raise exception 'address must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if not address ? 'country' or address -> 'country' = 'null'::jsonb then
    return address;
  end if;
  v_country := upper(btrim(address ->> 'country'));
  if jsonb_typeof(address -> 'country') <> 'string' or v_country !~ '^[A-Z]{2}$' then
    raise exception 'address.country is an ISO 3166-1 alpha-2 code, such as NL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_set(address, '{country}', to_jsonb(v_country));
end;
$$;
revoke execute on function "better_supabase"."legal_entity_address"(jsonb) from public, anon, authenticated;

-- Checks the identifiers a write set, after the write normalized them: the
-- IBAN's ISO 13616 check digits, the BIC's ISO 9362 form, the VAT number's
-- country prefix and the ISO/IEC 6523 ICD of the registration number.
create or replace function "better_supabase"."legal_entity_identifiers"(vat_number text, iban text, bic text, coc_number text, registration_scheme text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if iban is not null and not better_supabase.validate_iban(iban) then
    raise exception 'the IBAN''s check digits don''t match (ISO 13616)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if bic is not null and bic !~ '^[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits (ISO 9362)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if vat_number is not null and vat_number !~ '^[A-Z]{2}[0-9A-Z+*]{2,14}$' then
    raise exception 'a VAT number starts with its two-letter country prefix, such as NL or EL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and registration_scheme !~ '^[0-9]{4}$' then
    raise exception 'registration_scheme is a four-digit ISO/IEC 6523 ICD, such as 0106' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and coc_number is null then
    raise exception 'registration_scheme names the register of coc_number, which is empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_identifiers"(text, text, text, text, text) from public, anon, authenticated;

-- Checks the fiscal settings and fills the defaults: the first month of the
-- fiscal year (1 to 12) and the tax period (monthly or quarterly).
create or replace function "better_supabase"."legal_entity_fiscal"(fiscal jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_month text;
  v_period text;
begin
  if legal_entity_fiscal.fiscal is null or jsonb_typeof(legal_entity_fiscal.fiscal) <> 'object' then
    raise exception 'fiscal must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  v_month := coalesce(legal_entity_fiscal.fiscal ->> 'fiscalYearStartMonth', '1');
  v_period := coalesce(legal_entity_fiscal.fiscal ->> 'taxPeriod', 'quarterly');
  if v_month !~ '^[0-9]{1,2}$' or v_month::integer < 1 or v_month::integer > 12 then
    raise exception 'fiscalYearStartMonth must be a month from 1 to 12' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_period not in ('monthly', 'quarterly') then
    raise exception 'taxPeriod must be monthly or quarterly' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_build_object('fiscalYearStartMonth', v_month::integer, 'taxPeriod', v_period);
end;
$$;
revoke execute on function "better_supabase"."legal_entity_fiscal"(jsonb) from public, anon, authenticated;

-- Creates a legal entity. The first entity of an organization becomes its
-- default, and is_default makes a later one the default instead.

create or replace function "better_supabase"."create_legal_entity"(tenant uuid, code text, name text, address jsonb default null, vat_number text default null, coc_number text default null, iban text default null, bic text default null, logo_attachment_id uuid default null, default_currency text default null, fiscal jsonb default null, is_default boolean default false, registration_scheme text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_legal_entity.tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if nullif(trim(create_legal_entity.code), '') is null or nullif(trim(create_legal_entity.name), '') is null then
    raise exception 'a legal entity needs a code and a name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using create_legal_entity.tenant;
    end if;
  end;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || create_legal_entity.tenant::text, 0));
  if exists (select 1 from "better_supabase"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."code" = trim(create_legal_entity.code)) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  v_default := coalesce(create_legal_entity.is_default, false)
    or not exists (select 1 from "better_supabase"."legal_entities" x where x."tenant_id" = create_legal_entity.tenant and x."is_default");
  if v_default then
    update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
      where x."tenant_id" = create_legal_entity.tenant and x."is_default";
  end if;
  insert into "better_supabase"."legal_entities" ("tenant_id", "code", "name", "address", "vat_number", "coc_number", "iban", "bic", "logo_attachment_id", "default_currency", "fiscal", "is_default", "registration_scheme")
  values (create_legal_entity.tenant, trim(create_legal_entity.code), trim(create_legal_entity.name), "better_supabase"."legal_entity_address"(create_legal_entity.address),
    nullif(upper(regexp_replace(coalesce(create_legal_entity.vat_number, ''), '[\s.-]', '', 'g')), ''), nullif(trim(create_legal_entity.coc_number), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.iban, ''), '\s', '', 'g')), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.bic, ''), '\s', '', 'g')), ''),
    create_legal_entity.logo_attachment_id, nullif(upper(trim(create_legal_entity.default_currency)), ''),
    "better_supabase"."legal_entity_fiscal"(coalesce(create_legal_entity.fiscal, '{}'::jsonb)), v_default, nullif(trim(create_legal_entity.registration_scheme), ''))
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(v_row."vat_number", v_row."iban", v_row."bic", v_row."coc_number", v_row."registration_scheme");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) to authenticated, service_role;

-- Changes the keys present in patch (code, name, address, vat_number,
-- coc_number, iban, bic, registration_scheme, logo_attachment_id,
-- default_currency, fiscal). Only the identifiers in patch are checked, so an
-- older value doesn't block another change.
create or replace function "better_supabase"."update_legal_entity"(legal_entity_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_old "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."legal_entities" x where x."id" = update_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if update_legal_entity.patch is null or jsonb_typeof(update_legal_entity.patch) <> 'object' then
    raise exception 'patch must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using update_legal_entity.legal_entity_id;
    end if;
  end;
  if update_legal_entity.patch ? 'code' and nullif(trim(update_legal_entity.patch ->> 'code'), '') is null then
    raise exception 'code can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'name' and nullif(trim(update_legal_entity.patch ->> 'name'), '') is null then
    raise exception 'name can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'code' and exists (
    select 1 from "better_supabase"."legal_entities" x
    where x."tenant_id" = v_old."tenant_id" and x."code" = trim(update_legal_entity.patch ->> 'code') and x."id" <> v_old."id"
  ) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  update "better_supabase"."legal_entities" x set
    "code" = case when update_legal_entity.patch ? 'code' then trim(update_legal_entity.patch ->> 'code') else x."code" end,
    "name" = case when update_legal_entity.patch ? 'name' then trim(update_legal_entity.patch ->> 'name') else x."name" end,
    "address" = case when update_legal_entity.patch ? 'address' then "better_supabase"."legal_entity_address"(update_legal_entity.patch -> 'address') else x."address" end,
    "vat_number" = case when update_legal_entity.patch ? 'vat_number' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'vat_number', ''), '[\s.-]', '', 'g')), '') else x."vat_number" end,
    "coc_number" = case when update_legal_entity.patch ? 'coc_number' then nullif(trim(update_legal_entity.patch ->> 'coc_number'), '') else x."coc_number" end,
    "iban" = case when update_legal_entity.patch ? 'iban' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'iban', ''), '\s', '', 'g')), '') else x."iban" end,
    "bic" = case when update_legal_entity.patch ? 'bic' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'bic', ''), '\s', '', 'g')), '') else x."bic" end,
    "registration_scheme" = case when update_legal_entity.patch ? 'registration_scheme' then nullif(trim(update_legal_entity.patch ->> 'registration_scheme'), '') else x."registration_scheme" end,
    "logo_attachment_id" = case when update_legal_entity.patch ? 'logo_attachment_id' then nullif(update_legal_entity.patch ->> 'logo_attachment_id', '')::uuid else x."logo_attachment_id" end,
    "default_currency" = case when update_legal_entity.patch ? 'default_currency' then nullif(upper(trim(update_legal_entity.patch ->> 'default_currency')), '') else x."default_currency" end,
    "fiscal" = case when update_legal_entity.patch ? 'fiscal' then "better_supabase"."legal_entity_fiscal"(x."fiscal" || coalesce(update_legal_entity.patch -> 'fiscal', '{}'::jsonb)) else x."fiscal" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(
    case when update_legal_entity.patch ? 'vat_number' then v_row."vat_number" end,
    case when update_legal_entity.patch ? 'iban' then v_row."iban" end,
    case when update_legal_entity.patch ? 'bic' then v_row."bic" end,
    v_row."coc_number",
    case when update_legal_entity.patch ?| array['registration_scheme', 'coc_number'] then v_row."registration_scheme" end);
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) to authenticated, service_role;

-- Makes an active legal entity the organization's default.
create or replace function "better_supabase"."set_default_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_default_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if v_row."archived_at" is not null then
    raise exception 'an archived legal entity can''t be the default' using errcode = '22023', hint = 'LEGAL_ENTITY_ARCHIVED';
  end if;
  update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
    where x."tenant_id" = v_row."tenant_id" and x."is_default" and x."id" <> v_row."id";
  update "better_supabase"."legal_entities" x set "is_default" = true, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_default_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."set_default_legal_entity"(uuid) to authenticated, service_role;

-- Archives a legal entity, or restores it. The default can't be archived:
-- make another one the default first.
create or replace function "better_supabase"."set_legal_entity_archived"(legal_entity_id uuid, archived boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_archived.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."tenant_id"::text, 0));
  if coalesce(set_legal_entity_archived.archived, true) and v_row."is_default" then
    raise exception 'make another legal entity the default before archiving this one' using errcode = '22023', hint = 'LEGAL_ENTITY_DEFAULT';
  end if;
  update "better_supabase"."legal_entities" x set
    "archived_at" = case when coalesce(set_legal_entity_archived.archived, true) then coalesce(x."archived_at", now()) else null end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = get_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity"(uuid) to authenticated, service_role;

-- The default entity first, then by code. filters is { includeArchived, isDefault,
-- sort, direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749); includeArchived takes true, and archived entities stay out
-- without it.
create or replace function "better_supabase"."list_legal_entities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_legal_entities.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 200), 1), 500);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('isDefault') then
      raise exception 'facet is one of isDefault' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'isDefault' then (x."is_default")::text end) as v
      from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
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
      select 1 from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('code', 'name') then
    raise exception 'sort is one of code, name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."is_default", x."code", x."id") > ((v_after ->> 0)::boolean, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."is_default" asc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."is_default" <= (v_after ->> 0)::boolean
          and (
            (x."is_default" < (v_after ->> 0)::boolean)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" > (v_after ->> 1)::text)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."is_default" desc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."code", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."code" <= (v_after ->> 0)::text
          and (
            (x."code" < (v_after ->> 0)::text)
            or (x."code" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."code" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."legal_entities" x
      where x."tenant_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) to authenticated, service_role;

-- The legal entity a row belongs to: the given one when it is the
-- organization's, otherwise the organization's default. Null means the
-- organization has no legal entity yet, which is how a single-entity
-- organization runs with no configuration. Other modules call this with a
-- legal_entity_id column that may be null.
create or replace function "better_supabase"."legal_entity_of"(tenant uuid, id uuid default null)
returns uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if legal_entity_of.id is not null then
    select x."id" into v_id from "better_supabase"."legal_entities" x
      where x."id" = legal_entity_of.id and x."tenant_id" = legal_entity_of.tenant;
    if v_id is null then
      raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
    end if;
    return v_id;
  end if;
  select x."id" into v_id from "better_supabase"."legal_entities" x
    where x."tenant_id" = legal_entity_of.tenant and x."is_default";
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_of"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."legal_entity_of"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity_settings"(legal_entity_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s."key", s."value"), '{}'::jsonb)
  from "better_supabase"."legal_entity_settings" s
  where s."legal_entity_id" = get_legal_entity_settings.legal_entity_id
$$;
revoke execute on function "better_supabase"."get_legal_entity_settings"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity_settings"(uuid) to authenticated, service_role;

-- Stores one setting of a legal entity. value takes the same envelope as
-- set_organization_setting: { "value": ... }.
create or replace function "better_supabase"."set_legal_entity_setting"(legal_entity_id uuid, key text, value jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_entity_settings" ("tenant_id", "legal_entity_id", "key", "value")
  values (v_tenant, set_legal_entity_setting.legal_entity_id, set_legal_entity_setting.key, coalesce(set_legal_entity_setting.value -> 'value', 'null'::jsonb))
  on conflict ("legal_entity_id", "key") do update
    set "value" = excluded."value", "updated_by" = auth.uid(), "updated_at" = now()
  returning "value" into v_value;
  return v_value;
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."reset_legal_entity_setting"(legal_entity_id uuid, key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = reset_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  delete from "better_supabase"."legal_entity_settings" s
    where s."legal_entity_id" = reset_legal_entity_setting.legal_entity_id and s."key" = reset_legal_entity_setting.key;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) to authenticated, service_role;

-- One setting for a legal entity: its own value, else the organization's
-- value, else { "source": "default", "value": null }, where the caller applies
-- the code default. Without a legal entity the organization's default entity
-- answers. Reads as the caller, so the settings the caller may not read count
-- as unset.
create or replace function "better_supabase"."resolve_setting"(tenant uuid, key text, legal_entity uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entity uuid;
  v_value jsonb;
begin
  v_entity := "better_supabase"."legal_entity_of"(resolve_setting.tenant, resolve_setting.legal_entity);
  if v_entity is not null then
    select s."value" into v_value from "better_supabase"."legal_entity_settings" s
      where s."legal_entity_id" = v_entity and s."key" = resolve_setting.key;
    if found then
      return jsonb_build_object('value', v_value, 'source', 'legal_entity', 'legalEntityId', v_entity);
    end if;
  end if;
  select s."value" into v_value from "better_supabase"."organization_settings" s
    where s."tenant_id" = resolve_setting.tenant and s."key" = resolve_setting.key;
  if found then
    return jsonb_build_object('value', v_value, 'source', 'organization', 'legalEntityId', v_entity);
  end if;
  return jsonb_build_object('value', null, 'source', 'default', 'legalEntityId', v_entity);
end;
$$;
revoke execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."legal_entities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."legal_entity_settings" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entity_settings" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entity_settings" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entity_settings" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."legal_entities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."legal_entity_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block-data legal-entities
-- @bsb-hash sha256:2f562e0fc37b73534d82eec86c0b9b2fbd8131c55be9ab68dee46882609313a6
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('legal-entities', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block legal-entities@1 managed
-- @bsb-hash sha256:aeaab0c058d5b53d8129b7f310be15893ea692cc6f90c6fbd16374a2b5b336f9
-- Several legal entities inside one organization, each with its VAT and chamber numbers, bank account, logo and fiscal settings and one default per organization. Settings resolve from the legal entity to the organization to the code default, and options.on adds a nullable legal_entity_id to invoices, quotes, orders, numbering, accounting, inventory locations and settings; null means the default entity.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Legal entities inside one organization (ADR 0142): their details, the
-- default entity, per-entity settings, and the optional legal_entity_id
-- column on the tables blocks.legal-entities.options.on names.

-- The legal entities of an organization: the companies that issue documents,
-- keep books and pay tax. Contacts, products and members stay shared.
create table "better_supabase"."legal_entities" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "code" text not null constraint bsb_legal_entities_code_check check ("code" ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,31}$'),
  "name" text not null constraint bsb_legal_entities_name_check check (length("name") >= 1 and length("name") <= 200),
  "address" jsonb not null default '{}'::jsonb constraint bsb_legal_entities_address_check check (jsonb_typeof("address") = 'object'),
  "vat_number" text constraint bsb_legal_entities_vat_number_check check ("vat_number" is null or length("vat_number") >= 1 and length("vat_number") <= 50),
  "coc_number" text constraint bsb_legal_entities_coc_number_check check ("coc_number" is null or length("coc_number") >= 1 and length("coc_number") <= 50),
  "iban" text constraint bsb_legal_entities_iban_check check ("iban" is null or length("iban") >= 1 and length("iban") <= 34),
  "bic" text constraint bsb_legal_entities_bic_check check ("bic" is null or length("bic") >= 1 and length("bic") <= 11),
  -- The ISO/IEC 6523 ICD of coc_number's register, such as 0106 for the Dutch
  -- chamber of commerce: four digits.
  "registration_scheme" text constraint bsb_legal_entities_registration_scheme_check check ("registration_scheme" is null or "registration_scheme" ~ '^[0-9]{4}$'),
  "logo_attachment_id" uuid,
  "default_currency" text constraint bsb_legal_entities_default_currency_check check ("default_currency" is null or "default_currency" ~ '^[A-Z]{3}$'),
  -- { "fiscalYearStartMonth": 1 to 12, "taxPeriod": "monthly" or "quarterly" }.
  "fiscal" jsonb not null default '{"fiscalYearStartMonth": 1, "taxPeriod": "quarterly"}'::jsonb constraint bsb_legal_entities_fiscal_check check (jsonb_typeof("fiscal") = 'object'),
  "is_default" boolean not null default false,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "code"),
  unique ("org_id", "id"),
  constraint bsb_legal_entities_check check (not ("is_default" and "archived_at" is not null))
);
-- One default entity per organization.
create unique index "legal_entities_default_idx" on "better_supabase"."legal_entities" ("org_id") where "is_default";
create index "legal_entities_logo_idx" on "better_supabase"."legal_entities" ("logo_attachment_id") where "logo_attachment_id" is not null;
alter table "better_supabase"."legal_entities" enable row level security;
revoke all on "better_supabase"."legal_entities" from public, anon, authenticated;
grant select on "better_supabase"."legal_entities" to authenticated;
grant all on "better_supabase"."legal_entities" to service_role;
create policy bsb_legal_entities_read on "better_supabase"."legal_entities"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));

-- Settings that differ per legal entity; resolve_setting falls back to the
-- organization's setting, then to the code default.
create table "better_supabase"."legal_entity_settings" (
  "org_id" uuid not null,
  "legal_entity_id" uuid not null,
  "key" text not null constraint bsb_legal_entity_settings_key_check check ("key" ~ '^[A-Za-z][A-Za-z0-9_.:-]{0,127}$'),
  "value" jsonb not null,
  "updated_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "updated_at" timestamptz not null default now(),
  primary key ("legal_entity_id", "key"),
  foreign key ("org_id", "legal_entity_id") references "better_supabase"."legal_entities" ("org_id", "id") on delete cascade
);
create index "legal_entity_settings_tenant_idx" on "better_supabase"."legal_entity_settings" ("org_id", "legal_entity_id");
create index "legal_entity_settings_updated_by_idx" on "better_supabase"."legal_entity_settings" ("updated_by") where "updated_by" is not null;
alter table "better_supabase"."legal_entity_settings" enable row level security;
revoke all on "better_supabase"."legal_entity_settings" from public, anon, authenticated;
grant select on "better_supabase"."legal_entity_settings" to authenticated;
grant all on "better_supabase"."legal_entity_settings" to service_role;
create policy bsb_legal_entity_settings_read on "better_supabase"."legal_entity_settings"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))));




-- The address with its country as an ISO 3166-1 alpha-2 code in upper case.
create or replace function "better_supabase"."legal_entity_address"(address jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_country text;
begin
  if address is null then
    return '{}'::jsonb;
  end if;
  if jsonb_typeof(address) <> 'object' then
    raise exception 'address must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if not address ? 'country' or address -> 'country' = 'null'::jsonb then
    return address;
  end if;
  v_country := upper(btrim(address ->> 'country'));
  if jsonb_typeof(address -> 'country') <> 'string' or v_country !~ '^[A-Z]{2}$' then
    raise exception 'address.country is an ISO 3166-1 alpha-2 code, such as NL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_set(address, '{country}', to_jsonb(v_country));
end;
$$;
revoke execute on function "better_supabase"."legal_entity_address"(jsonb) from public, anon, authenticated;

-- Checks the identifiers a write set, after the write normalized them: the
-- IBAN's ISO 13616 check digits, the BIC's ISO 9362 form, the VAT number's
-- country prefix and the ISO/IEC 6523 ICD of the registration number.
create or replace function "better_supabase"."legal_entity_identifiers"(vat_number text, iban text, bic text, coc_number text, registration_scheme text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if iban is not null and not better_supabase.validate_iban(iban) then
    raise exception 'the IBAN''s check digits don''t match (ISO 13616)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if bic is not null and bic !~ '^[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits (ISO 9362)' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if vat_number is not null and vat_number !~ '^[A-Z]{2}[0-9A-Z+*]{2,14}$' then
    raise exception 'a VAT number starts with its two-letter country prefix, such as NL or EL' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and registration_scheme !~ '^[0-9]{4}$' then
    raise exception 'registration_scheme is a four-digit ISO/IEC 6523 ICD, such as 0106' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if registration_scheme is not null and coc_number is null then
    raise exception 'registration_scheme names the register of coc_number, which is empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_identifiers"(text, text, text, text, text) from public, anon, authenticated;

-- Checks the fiscal settings and fills the defaults: the first month of the
-- fiscal year (1 to 12) and the tax period (monthly or quarterly).
create or replace function "better_supabase"."legal_entity_fiscal"(fiscal jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_month text;
  v_period text;
begin
  if legal_entity_fiscal.fiscal is null or jsonb_typeof(legal_entity_fiscal.fiscal) <> 'object' then
    raise exception 'fiscal must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  v_month := coalesce(legal_entity_fiscal.fiscal ->> 'fiscalYearStartMonth', '1');
  v_period := coalesce(legal_entity_fiscal.fiscal ->> 'taxPeriod', 'quarterly');
  if v_month !~ '^[0-9]{1,2}$' or v_month::integer < 1 or v_month::integer > 12 then
    raise exception 'fiscalYearStartMonth must be a month from 1 to 12' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_period not in ('monthly', 'quarterly') then
    raise exception 'taxPeriod must be monthly or quarterly' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  return jsonb_build_object('fiscalYearStartMonth', v_month::integer, 'taxPeriod', v_period);
end;
$$;
revoke execute on function "better_supabase"."legal_entity_fiscal"(jsonb) from public, anon, authenticated;

-- Creates a legal entity. The first entity of an organization becomes its
-- default, and is_default makes a later one the default instead.

create or replace function "better_supabase"."create_legal_entity"(tenant uuid, code text, name text, address jsonb default null, vat_number text default null, coc_number text default null, iban text default null, bic text default null, logo_attachment_id uuid default null, default_currency text default null, fiscal jsonb default null, is_default boolean default false, registration_scheme text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_default boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_legal_entity.tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if nullif(trim(create_legal_entity.code), '') is null or nullif(trim(create_legal_entity.name), '') is null then
    raise exception 'a legal entity needs a code and a name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using create_legal_entity.tenant;
    end if;
  end;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || create_legal_entity.tenant::text, 0));
  if exists (select 1 from "better_supabase"."legal_entities" x where x."org_id" = create_legal_entity.tenant and x."code" = trim(create_legal_entity.code)) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  v_default := coalesce(create_legal_entity.is_default, false)
    or not exists (select 1 from "better_supabase"."legal_entities" x where x."org_id" = create_legal_entity.tenant and x."is_default");
  if v_default then
    update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
      where x."org_id" = create_legal_entity.tenant and x."is_default";
  end if;
  insert into "better_supabase"."legal_entities" ("org_id", "code", "name", "address", "vat_number", "coc_number", "iban", "bic", "logo_attachment_id", "default_currency", "fiscal", "is_default", "registration_scheme")
  values (create_legal_entity.tenant, trim(create_legal_entity.code), trim(create_legal_entity.name), "better_supabase"."legal_entity_address"(create_legal_entity.address),
    nullif(upper(regexp_replace(coalesce(create_legal_entity.vat_number, ''), '[\s.-]', '', 'g')), ''), nullif(trim(create_legal_entity.coc_number), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.iban, ''), '\s', '', 'g')), ''), nullif(upper(regexp_replace(coalesce(create_legal_entity.bic, ''), '\s', '', 'g')), ''),
    create_legal_entity.logo_attachment_id, nullif(upper(trim(create_legal_entity.default_currency)), ''),
    "better_supabase"."legal_entity_fiscal"(coalesce(create_legal_entity.fiscal, '{}'::jsonb)), v_default, nullif(trim(create_legal_entity.registration_scheme), ''))
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(v_row."vat_number", v_row."iban", v_row."bic", v_row."coc_number", v_row."registration_scheme");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) from public, anon;
grant execute on function "better_supabase"."create_legal_entity"(uuid, text, text, jsonb, text, text, text, text, uuid, text, jsonb, boolean, text) to authenticated, service_role;

-- Changes the keys present in patch (code, name, address, vat_number,
-- coc_number, iban, bic, registration_scheme, logo_attachment_id,
-- default_currency, fiscal). Only the identifiers in patch are checked, so an
-- older value doesn't block another change.
create or replace function "better_supabase"."update_legal_entity"(legal_entity_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
  v_old "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_old from "better_supabase"."legal_entities" x where x."id" = update_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."org_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_old."org_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  if update_legal_entity.patch is null or jsonb_typeof(update_legal_entity.patch) <> 'object' then
    raise exception 'patch must be an object' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using update_legal_entity.legal_entity_id;
    end if;
  end;
  if update_legal_entity.patch ? 'code' and nullif(trim(update_legal_entity.patch ->> 'code'), '') is null then
    raise exception 'code can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'name' and nullif(trim(update_legal_entity.patch ->> 'name'), '') is null then
    raise exception 'name can''t be empty' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if update_legal_entity.patch ? 'code' and exists (
    select 1 from "better_supabase"."legal_entities" x
    where x."org_id" = v_old."org_id" and x."code" = trim(update_legal_entity.patch ->> 'code') and x."id" <> v_old."id"
  ) then
    raise exception 'a legal entity with this code exists' using errcode = '23505', hint = 'LEGAL_ENTITY_CODE_TAKEN';
  end if;
  update "better_supabase"."legal_entities" x set
    "code" = case when update_legal_entity.patch ? 'code' then trim(update_legal_entity.patch ->> 'code') else x."code" end,
    "name" = case when update_legal_entity.patch ? 'name' then trim(update_legal_entity.patch ->> 'name') else x."name" end,
    "address" = case when update_legal_entity.patch ? 'address' then "better_supabase"."legal_entity_address"(update_legal_entity.patch -> 'address') else x."address" end,
    "vat_number" = case when update_legal_entity.patch ? 'vat_number' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'vat_number', ''), '[\s.-]', '', 'g')), '') else x."vat_number" end,
    "coc_number" = case when update_legal_entity.patch ? 'coc_number' then nullif(trim(update_legal_entity.patch ->> 'coc_number'), '') else x."coc_number" end,
    "iban" = case when update_legal_entity.patch ? 'iban' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'iban', ''), '\s', '', 'g')), '') else x."iban" end,
    "bic" = case when update_legal_entity.patch ? 'bic' then nullif(upper(regexp_replace(coalesce(update_legal_entity.patch ->> 'bic', ''), '\s', '', 'g')), '') else x."bic" end,
    "registration_scheme" = case when update_legal_entity.patch ? 'registration_scheme' then nullif(trim(update_legal_entity.patch ->> 'registration_scheme'), '') else x."registration_scheme" end,
    "logo_attachment_id" = case when update_legal_entity.patch ? 'logo_attachment_id' then nullif(update_legal_entity.patch ->> 'logo_attachment_id', '')::uuid else x."logo_attachment_id" end,
    "default_currency" = case when update_legal_entity.patch ? 'default_currency' then nullif(upper(trim(update_legal_entity.patch ->> 'default_currency')), '') else x."default_currency" end,
    "fiscal" = case when update_legal_entity.patch ? 'fiscal' then "better_supabase"."legal_entity_fiscal"(x."fiscal" || coalesce(update_legal_entity.patch -> 'fiscal', '{}'::jsonb)) else x."fiscal" end,
    "updated_at" = now()
  where x."id" = v_old."id"
  returning * into v_row;
  perform "better_supabase"."legal_entity_identifiers"(
    case when update_legal_entity.patch ? 'vat_number' then v_row."vat_number" end,
    case when update_legal_entity.patch ? 'iban' then v_row."iban" end,
    case when update_legal_entity.patch ? 'bic' then v_row."bic" end,
    v_row."coc_number",
    case when update_legal_entity.patch ?| array['registration_scheme', 'coc_number'] then v_row."registration_scheme" end);
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_legal_entity_update"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_legal_entity"(uuid, jsonb) to authenticated, service_role;

-- Makes an active legal entity the organization's default.
create or replace function "better_supabase"."set_default_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_default_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."org_id"::text, 0));
  if v_row."archived_at" is not null then
    raise exception 'an archived legal entity can''t be the default' using errcode = '22023', hint = 'LEGAL_ENTITY_ARCHIVED';
  end if;
  update "better_supabase"."legal_entities" x set "is_default" = false, "updated_at" = now()
    where x."org_id" = v_row."org_id" and x."is_default" and x."id" <> v_row."id";
  update "better_supabase"."legal_entities" x set "is_default" = true, "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_default_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."set_default_legal_entity"(uuid) to authenticated, service_role;

-- Archives a legal entity, or restores it. The default can't be archived:
-- make another one the default first.
create or replace function "better_supabase"."set_legal_entity_archived"(legal_entity_id uuid, archived boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_archived.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('legal_entities:' || v_row."org_id"::text, 0));
  if coalesce(set_legal_entity_archived.archived, true) and v_row."is_default" then
    raise exception 'make another legal entity the default before archiving this one' using errcode = '22023', hint = 'LEGAL_ENTITY_DEFAULT';
  end if;
  update "better_supabase"."legal_entities" x set
    "archived_at" = case when coalesce(set_legal_entity_archived.archived, true) then coalesce(x."archived_at", now()) else null end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_archived"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity"(legal_entity_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_entities"%rowtype;
begin
  select * into v_row from "better_supabase"."legal_entities" x where x."id" = get_legal_entity.legal_entity_id;
  if not found then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'code', v_row."code", 'name', v_row."name", 'address', v_row."address", 'vatNumber', v_row."vat_number", 'cocNumber', v_row."coc_number", 'iban', v_row."iban", 'bic', v_row."bic", 'registrationScheme', v_row."registration_scheme", 'logoAttachmentId', v_row."logo_attachment_id", 'defaultCurrency', v_row."default_currency", 'fiscal', v_row."fiscal", 'isDefault', v_row."is_default", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_legal_entity"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity"(uuid) to authenticated, service_role;

-- The default entity first, then by code. filters is { includeArchived, isDefault,
-- sort, direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749); includeArchived takes true, and archived entities stay out
-- without it.
create or replace function "better_supabase"."list_legal_entities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_legal_entities.filters, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 200), 1), 500);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('isDefault') then
      raise exception 'facet is one of isDefault' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'isDefault' then (x."is_default")::text end) as v
      from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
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
      select 1 from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('code', 'name') then
    raise exception 'sort is one of code, name' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."is_default", x."code", x."id") > ((v_after ->> 0)::boolean, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."is_default" asc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."is_default")::text, (x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."is_default" <= (v_after ->> 0)::boolean
          and (
            (x."is_default" < (v_after ->> 0)::boolean)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" > (v_after ->> 1)::text)
            or (x."is_default" = (v_after ->> 0)::boolean and x."code" = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."is_default" desc, x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."code", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."code" <= (v_after ->> 0)::text
          and (
            (x."code" < (v_after ->> 0)::text)
            or (x."code" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."code" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'LEGAL_ENTITY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'code', x."code", 'name', x."name", 'address', x."address", 'vatNumber', x."vat_number", 'cocNumber', x."coc_number", 'iban', x."iban", 'bic', x."bic", 'registrationScheme', x."registration_scheme", 'logoAttachmentId', x."logo_attachment_id", 'defaultCurrency', x."default_currency", 'fiscal', x."fiscal", 'isDefault', x."is_default", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."legal_entities" x
      where x."org_id" = list_legal_entities.tenant
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (
      not (
        v_filters -> 'isDefault' is not null
        and jsonb_typeof(v_filters -> 'isDefault') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'isDefault') = 'array'
          and jsonb_array_length(v_filters -> 'isDefault') = 0
        )
      )
      or x."is_default"::text = any((case
        when jsonb_typeof(v_filters -> 'isDefault') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'isDefault'))
        else array[v_filters ->> 'isDefault']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_legal_entities"(uuid, jsonb) to authenticated, service_role;

-- The legal entity a row belongs to: the given one when it is the
-- organization's, otherwise the organization's default. Null means the
-- organization has no legal entity yet, which is how a single-entity
-- organization runs with no configuration. Other modules call this with a
-- legal_entity_id column that may be null.
create or replace function "better_supabase"."legal_entity_of"(tenant uuid, id uuid default null)
returns uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if legal_entity_of.id is not null then
    select x."id" into v_id from "better_supabase"."legal_entities" x
      where x."id" = legal_entity_of.id and x."org_id" = legal_entity_of.tenant;
    if v_id is null then
      raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
    end if;
    return v_id;
  end if;
  select x."id" into v_id from "better_supabase"."legal_entities" x
    where x."org_id" = legal_entity_of.tenant and x."is_default";
  return v_id;
end;
$$;
revoke execute on function "better_supabase"."legal_entity_of"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."legal_entity_of"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_legal_entity_settings"(legal_entity_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s."key", s."value"), '{}'::jsonb)
  from "better_supabase"."legal_entity_settings" s
  where s."legal_entity_id" = get_legal_entity_settings.legal_entity_id
$$;
revoke execute on function "better_supabase"."get_legal_entity_settings"(uuid) from public, anon;
grant execute on function "better_supabase"."get_legal_entity_settings"(uuid) to authenticated, service_role;

-- Stores one setting of a legal entity. value takes the same envelope as
-- set_organization_setting: { "value": ... }.
create or replace function "better_supabase"."set_legal_entity_setting"(legal_entity_id uuid, key text, value jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_value jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."org_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = set_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_entity_settings" ("org_id", "legal_entity_id", "key", "value")
  values (v_tenant, set_legal_entity_setting.legal_entity_id, set_legal_entity_setting.key, coalesce(set_legal_entity_setting.value -> 'value', 'null'::jsonb))
  on conflict ("legal_entity_id", "key") do update
    set "value" = excluded."value", "updated_by" = auth.uid(), "updated_at" = now()
  returning "value" into v_value;
  return v_value;
end;
$$;
revoke execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."set_legal_entity_setting"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."reset_legal_entity_setting"(legal_entity_id uuid, key text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."org_id" into v_tenant from "better_supabase"."legal_entities" x where x."id" = reset_legal_entity_setting.legal_entity_id;
  if v_tenant is null then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.read'), false)) then
    raise exception 'legal entity not found' using errcode = 'P0002', hint = 'LEGAL_ENTITY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'legal_entities.manage'), false)) then
    raise exception 'not allowed to manage legal entities' using errcode = '42501', hint = 'LEGAL_ENTITY_FORBIDDEN';
  end if;
  delete from "better_supabase"."legal_entity_settings" s
    where s."legal_entity_id" = reset_legal_entity_setting.legal_entity_id and s."key" = reset_legal_entity_setting.key;
  return found;
end;
$$;
revoke execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) from public, anon;
grant execute on function "better_supabase"."reset_legal_entity_setting"(uuid, text) to authenticated, service_role;

-- One setting for a legal entity: its own value, else the organization's
-- value, else { "source": "default", "value": null }, where the caller applies
-- the code default. Without a legal entity the organization's default entity
-- answers. Reads as the caller, so the settings the caller may not read count
-- as unset.
create or replace function "better_supabase"."resolve_setting"(tenant uuid, key text, legal_entity uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_entity uuid;
  v_value jsonb;
begin
  v_entity := "better_supabase"."legal_entity_of"(resolve_setting.tenant, resolve_setting.legal_entity);
  if v_entity is not null then
    select s."value" into v_value from "better_supabase"."legal_entity_settings" s
      where s."legal_entity_id" = v_entity and s."key" = resolve_setting.key;
    if found then
      return jsonb_build_object('value', v_value, 'source', 'legal_entity', 'legalEntityId', v_entity);
    end if;
  end if;
  select s."value" into v_value from "better_supabase"."organization_settings" s
    where s."org_id" = resolve_setting.tenant and s."key" = resolve_setting.key;
  if found then
    return jsonb_build_object('value', v_value, 'source', 'organization', 'legalEntityId', v_entity);
  end if;
  return jsonb_build_object('value', null, 'source', 'default', 'legalEntityId', v_entity);
end;
$$;
revoke execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."resolve_setting"(uuid, text, uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."legal_entities" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entities" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entities" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entities" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."legal_entity_settings" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('legal_entities.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."legal_entity_settings" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."legal_entity_settings" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."legal_entity_settings" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."legal_entities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."legal_entity_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_157_legal_entities.sql
-- better-supabase module: legal-entities
-- @bsb-block-data legal-entities
-- @bsb-hash sha256:2f562e0fc37b73534d82eec86c0b9b2fbd8131c55be9ab68dee46882609313a6
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('legal-entities', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
