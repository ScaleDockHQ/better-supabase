-- ==== alone: schema supabase/schemas/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block consents@3 managed
-- @bsb-hash sha256:7949ce895de447fd216334697b02ce3941208f4a30601f9b9358f1a88e3908e6
-- Consent per record and purpose: the purposes an organization asks consent for with their lawful basis and version, each decision with who made it (the person or a representative) and its signature, form or file as evidence, withdrawals and expiry. consent_active() answers whether processing may go ahead.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Consent per record and purpose: what an organization asks consent for, each
-- decision with who made it and its evidence, withdrawals and expiry.
create table "better_supabase"."consent_purposes" (
  "id" uuid primary key default gen_random_uuid(),
  -- Null for a system purpose every organization uses.
  "tenant_id" uuid,
  "key" text not null constraint bsb_consent_purposes_key_check check ("key" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "title" text not null constraint bsb_consent_purposes_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_consent_purposes_description_check check ("description" is null or length("description") <= 4000),
  "legal_basis" text not null default 'consent' constraint bsb_consent_purposes_legal_basis_check check ("legal_basis" in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest')),
  "version" text not null default '1' constraint bsb_consent_purposes_version_check check (length("version") >= 1 and length("version") <= 40),
  "requires_signature" boolean not null default false,
  "valid_months" integer constraint bsb_consent_purposes_valid_months_check check ("valid_months" is null or "valid_months" >= 1 and "valid_months" <= 1200),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "consent_purposes_key_idx" on "better_supabase"."consent_purposes" ("tenant_id", "key", "version") nulls not distinct;
alter table "better_supabase"."consent_purposes" enable row level security;
revoke all on "better_supabase"."consent_purposes" from public, anon, authenticated;
grant select on "better_supabase"."consent_purposes" to authenticated;
grant all on "better_supabase"."consent_purposes" to service_role;
create policy bsb_consent_purposes_read on "better_supabase"."consent_purposes"
  for select to authenticated
  using ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())));
create table "better_supabase"."consents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "purpose_id" uuid not null references "better_supabase"."consent_purposes" ("id") on delete restrict,
  "subject_type" text not null,
  "subject_id" text not null,
  "given_by" text not null default 'self' constraint bsb_consents_given_by_check check ("given_by" in ('self', 'representative')),
  -- The contact person who decided for the record, when a representative did.
  "given_by_contact_id" uuid,
  "grantor_id" uuid,
  "status" text not null constraint bsb_consents_status_check check ("status" in ('granted', 'refused', 'withdrawn', 'expired')),
  "scope" jsonb not null default '{}'::jsonb constraint bsb_consents_scope_check check (jsonb_typeof("scope") = 'object'),
  -- When the decision was made, for a refusal too.
  "granted_at" timestamptz not null default now(),
  "expires_at" timestamptz,
  "withdrawn_at" timestamptz,
  "withdrawn_reason" text constraint bsb_consents_withdrawn_reason_check check ("withdrawn_reason" is null or length("withdrawn_reason") <= 1000),
  "signature_id" uuid,
  "submission_id" uuid,
  "attachment_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_consents_check check ("given_by" <> 'representative' or "given_by_contact_id" is not null),
  constraint bsb_consents_check1 check ("status" <> 'withdrawn' or "withdrawn_at" is not null)
);
-- One grant in force per record and purpose version.
create unique index "consents_granted_idx" on "better_supabase"."consents" ("subject_type", "subject_id", "purpose_id") where "status" = 'granted';
create index "consents_subject_idx" on "better_supabase"."consents" ("tenant_id", "subject_type", "subject_id", "created_at" desc);
create index "consents_purpose_idx" on "better_supabase"."consents" ("purpose_id");
create index "consents_expiry_idx" on "better_supabase"."consents" ("expires_at") where "status" = 'granted' and "expires_at" is not null;
alter table "better_supabase"."consents" enable row level security;
revoke all on "better_supabase"."consents" from public, anon, authenticated;
grant select on "better_supabase"."consents" to authenticated;
grant all on "better_supabase"."consents" to service_role;
create policy bsb_consents_read on "better_supabase"."consents"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and coalesce("better_supabase"."can_subject"("better_supabase"."consents"."subject_type", "better_supabase"."consents"."subject_id", 'read'), false)) or "grantor_id" = (select auth.uid()));


-- A signal a browser or consent platform sent for a record: the Sec-GPC header,
-- an IAB TCF v2.2 TC string or a GPP string, with what was parsed from it.
create table "better_supabase"."consent_signals" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "kind" text not null constraint bsb_consent_signals_kind_check check ("kind" in ('gpc', 'tcf', 'gpp')),
  "raw" text not null constraint bsb_consent_signals_raw_check check (length("raw") >= 1 and length("raw") <= 8192),
  "parsed" jsonb not null default '{}'::jsonb constraint bsb_consent_signals_parsed_check check (jsonb_typeof("parsed") = 'object'),
  "consent_ids" uuid[] not null default '{}',
  "created_by" uuid,
  "received_at" timestamptz not null default now()
);
create index "consent_signals_subject_idx" on "better_supabase"."consent_signals" ("tenant_id", "subject_type", "subject_id", "received_at" desc);
alter table "better_supabase"."consent_signals" enable row level security;
revoke all on "better_supabase"."consent_signals" from public, anon, authenticated;
grant select on "better_supabase"."consent_signals" to authenticated;
grant all on "better_supabase"."consent_signals" to service_role;
create policy bsb_consent_signals_read on "better_supabase"."consent_signals"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read')) or "created_by" = (select auth.uid()));

-- A receipt for one consent decision: the document handed to the person, with
-- the SHA-256 of its text. One receipt per consent and status, never changed.
create table "better_supabase"."consent_receipts" (
  "id" uuid primary key,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "consent_id" uuid not null references "better_supabase"."consents" ("id") on delete cascade,
  "status" text not null,
  "receipt" jsonb not null constraint bsb_consent_receipts_receipt_check check (jsonb_typeof("receipt") = 'object'),
  "digest" text not null constraint bsb_consent_receipts_digest_check check ("digest" ~ '^[0-9a-f]{64}$'),
  "issued_at" timestamptz not null default now(),
  unique ("consent_id", "status")
);
create index "consent_receipts_tenant_idx" on "better_supabase"."consent_receipts" ("tenant_id", "issued_at" desc);
alter table "better_supabase"."consent_receipts" enable row level security;
revoke all on "better_supabase"."consent_receipts" from public, anon, authenticated;
grant select on "better_supabase"."consent_receipts" to authenticated;
grant all on "better_supabase"."consent_receipts" to service_role;
create policy bsb_consent_receipts_read on "better_supabase"."consent_receipts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- Creates or changes the purpose with key and version: what the organization
-- asks consent for, its lawful basis, whether it takes a signature and how many
-- months a consent lasts. A null tenant saves a system purpose every
-- organization uses, which takes the service role.
create or replace function "better_supabase"."upsert_consent_purpose"(
  tenant uuid,
  key text,
  title text,
  version text default '1',
  description text default null,
  legal_basis text default 'consent',
  requires_signature boolean default false,
  valid_months integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
  v_key text := lower(trim(upsert_consent_purpose.key));
  v_title text := trim(upsert_consent_purpose.title);
  v_version text := coalesce(nullif(trim(upsert_consent_purpose.version), ''), '1');
  v_description text := nullif(trim(upsert_consent_purpose.description), '');
  v_basis text := coalesce(upsert_consent_purpose.legal_basis, 'consent');
  v_signature boolean := coalesce(upsert_consent_purpose.requires_signature, false);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if upsert_consent_purpose.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'only the service role saves a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_consent_purpose.tenant is not null and coalesce(better_supabase.can('tenant', upsert_consent_purpose.tenant, 'consents.manage'), false))) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a purpose key is lowercase letters, digits, _, - and ., at most 63 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a purpose needs a title of 1 to 200 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_version) > 40 then
    raise exception 'a purpose version is at most 40 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_description) > 4000 then
    raise exception 'a purpose description is at most 4000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_basis not in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest') then
    raise exception 'legal_basis is one of consent, contract, legal_obligation, vital_interest, public_task and legitimate_interest' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if upsert_consent_purpose.valid_months is not null and upsert_consent_purpose.valid_months not between 1 and 1200 then
    raise exception 'valid_months is between 1 and 1200' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x
  where (x."tenant_id" = upsert_consent_purpose.tenant or (x."tenant_id" is null and upsert_consent_purpose.tenant is null))
    and x."key" = v_key and x."version" = v_version
  for update;
  if found then
    if v_row."archived_at" is not null then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    update "better_supabase"."consent_purposes" x set
      "title" = v_title,
    "description" = v_description,
      "legal_basis" = v_basis,
      "requires_signature" = v_signature,
    "updated_at" = now(),
      "valid_months" = upsert_consent_purpose.valid_months
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."consent_purposes" ("tenant_id", "key", "title", "description", "legal_basis", "version", "requires_signature", "valid_months")
    values (upsert_consent_purpose.tenant, v_key, v_title, v_description, v_basis, v_version, v_signature, upsert_consent_purpose.valid_months)
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) from public, anon;
grant execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) to authenticated, service_role;

-- Archives a purpose: no new consent can be recorded for it, and the consents
-- already given stay as they are.
create or replace function "better_supabase"."archive_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = archive_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role archives a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_consent_purpose"(uuid) to authenticated, service_role;

-- Restores an archived purpose: new consents can be recorded for it again.
create or replace function "better_supabase"."restore_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = restore_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role restores a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = null
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_consent_purpose"(uuid) to authenticated, service_role;

-- The purposes an organization asks consent for: its own and the system ones,
-- by key, the newest version first.
create or replace function "better_supabase"."list_consent_purposes"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key", x."created_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_purposes" x
    where (x."tenant_id" = list_consent_purposes.tenant or x."tenant_id" is null)
      and (coalesce(list_consent_purposes.include_archived, false) or x."archived_at" is null)
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) to authenticated, service_role;

-- The purposes as a keyset page: the organization's own and the system ones, by key, the newest version first (ADR 1077). filters is { key, legalBasis (each a value or a list), archived, search (key and title), sort (key, createdAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_consent_purposes"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_consent_purposes.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or page_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('legalBasis') then
      raise exception 'facet is one of legalBasis' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'legalBasis' then (x."legal_basis"::text)::text end) as v
      from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'createdAt') then
    raise exception 'sort is one of key, createdAt' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) to authenticated, service_role;

-- One purpose, or a not-found error. Any member of the organization reads its own and the system purposes.
create or replace function "better_supabase"."get_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes"%rowtype;
begin
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = get_consent_purpose.purpose_id;
  if not found then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."get_consent_purpose"(uuid) to authenticated, service_role;

-- Records a decision on a purpose for record subject_type/subject_id: status
-- granted or refused. A representative names the contact who decided. The
-- decision ends the grant it replaces. evidence is { signatureId,
-- submissionId, attachmentId }; a purpose that requires a signature needs
-- signatureId to grant.
create or replace function "better_supabase"."record_consent"(
  subject_type text,
  subject_id text,
  purpose_key text,
  status text,
  given_by text default 'self',
  given_by_contact_id uuid default null,
  expires_at timestamptz default null,
  scope jsonb default '{}'::jsonb,
  evidence jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_purpose "better_supabase"."consent_purposes";
  v_row "better_supabase"."consents";
  v_given_by text := coalesce(record_consent.given_by, 'self');
  v_contact uuid := record_consent.given_by_contact_id;
  v_scope jsonb := coalesce(record_consent.scope, '{}'::jsonb);
  v_evidence jsonb := coalesce(record_consent.evidence, '{}'::jsonb);
  v_until timestamptz := record_consent.expires_at;
  v_signature uuid;
  v_submission uuid;
  v_attachment uuid;
  v_representative uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_tenant := (null::text)::uuid;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record consent for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))) then
    v_representative := null::uuid;
    if v_representative is not null then
      v_given_by := 'representative';
      v_contact := v_representative;
    else
      v_given_by := 'self';
      v_contact := null;
    end if;
  end if;
  if record_consent.status is null or record_consent.status not in ('granted', 'refused') then
    raise exception 'status is granted or refused; withdraw_consent withdraws a consent' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  -- An agent may refuse or withdraw for the person, never agree for them.
  if record_consent.status = 'granted' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  if v_given_by not in ('self', 'representative') then
    raise exception 'given_by is self or representative' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'self' and v_contact is not null then
    raise exception 'only a representative''s consent names a contact' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'representative' then
    if v_contact is null then
      raise exception 'a representative''s consent names the contact who gave it' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    if not true then
      raise exception 'the contact doesn''t represent this record with authority to act' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
  end if;
  if jsonb_typeof(v_scope) <> 'object' or jsonb_typeof(v_evidence) <> 'object' then
    raise exception 'scope and evidence are JSON objects' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = record_consent.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if not found then
    if exists (
      select 1 from "better_supabase"."consent_purposes" x
      where x."key" = record_consent.purpose_key and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    ) then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_evidence ? 'signatureId' and not pg_input_is_valid(v_evidence ->> 'signatureId', 'uuid') then
    raise exception 'evidence.signatureId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_signature := (v_evidence ->> 'signatureId')::uuid;
  if v_evidence ? 'submissionId' and not pg_input_is_valid(v_evidence ->> 'submissionId', 'uuid') then
    raise exception 'evidence.submissionId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_submission := (v_evidence ->> 'submissionId')::uuid;
  if v_evidence ? 'attachmentId' and not pg_input_is_valid(v_evidence ->> 'attachmentId', 'uuid') then
    raise exception 'evidence.attachmentId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_attachment := (v_evidence ->> 'attachmentId')::uuid;
  if record_consent.status = 'granted' and v_purpose."requires_signature" and v_signature is null then
    raise exception 'this purpose needs a signature to grant consent' using errcode = '22023', hint = 'CONSENT_SIGNATURE_REQUIRED';
  end if;
  if record_consent.status = 'refused' then
    v_until := null;
  elsif v_until is null and v_purpose."valid_months" is not null then
    v_until := now() + make_interval(months => v_purpose."valid_months");
  end if;
  if v_until is not null and v_until <= now() then
    raise exception 'expires_at is in the past' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_record"(uuid, text, text, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid, $5::text)', v_hook::oid::regproc)
        using v_tenant, record_consent.subject_type, record_consent.subject_id, v_purpose."id", record_consent.status;
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(), "withdrawn_reason" = 'superseded'
  where x."subject_type" = record_consent.subject_type and x."subject_id" = record_consent.subject_id
    and x."tenant_id" = v_tenant and x."status" = 'granted'
    and x."purpose_id" in (
      select y."id" from "better_supabase"."consent_purposes" y
      where y."key" = v_purpose."key" and (y."tenant_id" = v_tenant or y."tenant_id" is null)
    );
  insert into "better_supabase"."consents" ("tenant_id", "purpose_id", "subject_type", "subject_id", "given_by", "given_by_contact_id", "grantor_id", "status", "scope", "expires_at", "signature_id", "submission_id", "attachment_id", "created_by")
  values (v_tenant, v_purpose."id", record_consent.subject_type, record_consent.subject_id, v_given_by, v_contact, auth.uid(), record_consent.status, v_scope, v_until, v_signature, v_submission, v_attachment, auth.uid())
  returning * into v_row;
  if record_consent.status = 'granted' then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a granted consent. The service role, members with
-- consents.record who read the record, the record's own guest, a
-- representative with authority to act and whoever recorded it may withdraw.
create or replace function "better_supabase"."withdraw_consent"(consent_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_reason text := nullif(trim(withdraw_consent.reason), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = withdraw_consent.consent_id for update;
  if not found then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.record'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false) or coalesce(v_row."grantor_id" = auth.uid(), false)) then
    if (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
      raise exception 'not allowed to withdraw this consent' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if v_row."status" = 'withdrawn' then
    raise exception 'the consent is already withdrawn' using errcode = '22023', hint = 'CONSENT_ALREADY_WITHDRAWN';
  end if;
  if v_row."status" <> 'granted' then
    raise exception 'only a granted consent can be withdrawn' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(),
    "withdrawn_reason" = v_reason
  where x."id" = v_row."id"
  returning * into v_row;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."withdraw_consent"(uuid, text) from public, anon;
grant execute on function "better_supabase"."withdraw_consent"(uuid, text) to authenticated, service_role;

-- Whether record subject_type/subject_id has a consent in force for the
-- current version of purpose_key: granted and not past expires_at. False for
-- a caller who can't read the record's consents.
create or replace function "better_supabase"."consent_active"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_purpose uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(consent_active.subject_type, consent_active.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return false;
  end if;
  select x."id" into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = consent_active.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  return v_purpose is not null and exists (
    select 1 from "better_supabase"."consents" x
    where x."tenant_id" = v_tenant and x."purpose_id" = v_purpose
      and x."subject_type" = consent_active.subject_type and x."subject_id" = consent_active.subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_active"(text, text, text) from public, anon;
grant execute on function "better_supabase"."consent_active"(text, text, text) to authenticated, service_role;

-- The consents of a record: the latest decision per purpose key, or with
-- include_history every decision, the newest first.
create or replace function "better_supabase"."list_consents"(subject_type text, subject_id text, include_history boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consents.subject_type, list_consents.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consents of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(l.item order by l.key, l.created desc, l.id), '[]'::jsonb)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'purposeId', x."purpose_id", 'purposeKey', y."key", 'purposeTitle', y."title", 'purposeVersion', y."version", 'legalBasis', y."legal_basis", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'givenBy', x."given_by", 'givenByContactId', x."given_by_contact_id", 'givenByUserId', x."grantor_id", 'status', x."status", 'scope', coalesce(x."scope", '{}'::jsonb), 'grantedAt', x."granted_at", 'validUntil', x."expires_at", 'withdrawnAt', x."withdrawn_at", 'withdrawnReason', x."withdrawn_reason", 'signatureId', x."signature_id", 'submissionId', x."submission_id", 'attachmentId', x."attachment_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'active', (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))) as item, y."key" as key, x."created_at" as created, x."id" as id,
        row_number() over (partition by y."key" order by x."created_at" desc, x."id" desc) as n
      from "better_supabase"."consents" x
      join "better_supabase"."consent_purposes" y on y."id" = x."purpose_id"
      where x."tenant_id" = v_tenant
        and x."subject_type" = list_consents.subject_type and x."subject_id" = list_consents.subject_id
    ) l
    where coalesce(list_consents.include_history, false) or l.n = 1
  );
end;
$$;
revoke execute on function "better_supabase"."list_consents"(text, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_consents"(text, text, boolean) to authenticated, service_role;

-- Marks every granted consent past expires_at expired and records
-- consent.expired for each. Run it on a schedule; returns how many expired.
create or replace function "better_supabase"."expire_consents"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_count integer := 0;
begin
  for v_row in
    update "better_supabase"."consents" x set "status" = 'expired'
    where x."status" = 'granted' and x."expires_at" <= now()
    returning x.*
  loop
    select * into v_purpose from "better_supabase"."consent_purposes" y where y."id" = v_row."purpose_id";
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_consents"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_consents"() to service_role;

-- Parses the core and Disclosed Vendors segments of an IAB TCF v2 TC string.
create or replace function "better_supabase"."parse_tc_string"(tc_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_core text := split_part(coalesce(tc_string, ''), '.', 1);
  v_bits text := '';
  v_segment text;
  v_vendors varbit;
  v_max integer;
  v_at integer;
  v_first integer;
  v_last integer;
  v_ranges int4multirange;
  i integer;
begin
  if v_core !~ '^[A-Za-z0-9_-]{36,}$' then
    raise exception 'a TC string is base64url text of at least 36 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_core) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_core, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 213 then
    raise exception 'the TC string is shorter than a core segment' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if substring(v_bits from 1 for 6)::bit(6)::bigint <> 2 then
    raise exception 'only TCF v2 TC strings are supported' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- TCF v2.2 is policy version 4; the IAB stopped accepting earlier strings.
  if substring(v_bits from 133 for 6)::bit(6)::bigint < 4 then
    raise exception 'the TC string is older than TCF v2.2 (policy version 4)' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- The other segments follow in any order; the first 3 bits are the type, and
  -- 1 is Disclosed Vendors. TCF v2.3 made that segment mandatory.
  foreach v_segment in array (string_to_array(tc_string, '.'))[2:] loop
    if v_segment !~ '^[A-Za-z0-9_-]+$' then
      raise exception 'a TC string segment is base64url text' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    continue when (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', left(v_segment, 1)) - 1) >> 3 <> 1;
    select string_agg((strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', c) - 1)::bit(6)::text, '' order by n)::varbit into v_vendors
    from string_to_table(v_segment, null) with ordinality as t(c, n);
    if length(v_vendors) < 20 then
      raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_max := substring(v_vendors from 4 for 16)::bit(16)::integer;
    if get_bit(v_vendors, 19) = 0 then
      if length(v_vendors) < 20 + v_max then
        raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
      end if;
      select range_agg(int4range(k, k, '[]')) into v_ranges
      from generate_series(1, v_max) k where get_bit(v_vendors, 19 + k) = 1;
    else
      v_at := 33;
      for i in 1 .. substring(v_vendors from 21 for 12)::bit(12)::integer loop
        if length(v_vendors) < v_at + 16 then
          raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_first := substring(v_vendors from v_at + 1 for 16)::bit(16)::integer;
        v_last := v_first;
        if get_bit(v_vendors, v_at - 1) = 1 then
          if length(v_vendors) < v_at + 32 then
            raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
          end if;
          v_last := substring(v_vendors from v_at + 17 for 16)::bit(16)::integer;
          v_at := v_at + 16;
        end if;
        v_at := v_at + 17;
        if v_first < 1 or v_last < v_first then
          raise exception 'a Disclosed Vendors range starts after it ends' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_ranges := coalesce(v_ranges, '{}') + int4multirange(int4range(v_first, v_last, '[]'));
      end loop;
    end if;
    v_ranges := coalesce(v_ranges, '{}');
  end loop;
  return jsonb_build_object(
    'version', substring(v_bits from 1 for 6)::bit(6)::bigint,
    'created', to_jsonb(to_timestamp(substring(v_bits from 7 for 36)::bit(36)::bigint / 10.0)),
    'lastUpdated', to_jsonb(to_timestamp(substring(v_bits from 43 for 36)::bit(36)::bigint / 10.0)),
    'cmpId', substring(v_bits from 79 for 12)::bit(12)::bigint,
    'cmpVersion', substring(v_bits from 91 for 12)::bit(12)::bigint,
    'consentScreen', substring(v_bits from 103 for 6)::bit(6)::bigint,
    'consentLanguage', chr(65 + (substring(v_bits from 109 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 115 for 6)::bit(6)::int)),
    'vendorListVersion', substring(v_bits from 121 for 12)::bit(12)::bigint,
    'tcfPolicyVersion', substring(v_bits from 133 for 6)::bit(6)::bigint,
    'tcfV22', substring(v_bits from 133 for 6)::bit(6)::bigint >= 4,
    'isServiceSpecific', substring(v_bits from 139 for 1) = '1',
    'useNonStandardTexts', substring(v_bits from 140 for 1) = '1',
    'specialFeatureOptIns', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 12) k where substring(v_bits from 140 + k for 1) = '1'),
    'purposesConsent', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 152 + k for 1) = '1'),
    'purposesLiTransparency', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 176 + k for 1) = '1'),
    'purposeOneTreatment', substring(v_bits from 201 for 1) = '1',
    'publisherCc', chr(65 + (substring(v_bits from 202 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 208 for 6)::bit(6)::int)),
    'disclosedVendors', case when v_ranges is not null then (
      select coalesce(jsonb_agg(jsonb_build_array(lower(r), upper(r) - 1) order by lower(r)), '[]'::jsonb) from unnest(v_ranges) r
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."parse_tc_string"(text) from public, anon, authenticated;

-- Reads the header of a GPP string and keeps its sections.
create or replace function "better_supabase"."parse_gpp_string"(gpp_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_header text := split_part(coalesce(gpp_string, ''), '~', 1);
  v_bits text := '';
  i integer;
  v_sections jsonb;
begin
  if v_header !~ '^[A-Za-z0-9_-]{4,}$' then
    raise exception 'a GPP string starts with a base64url header' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_header) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_header, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 12 or substring(v_bits from 1 for 6)::bit(6)::int <> 3 then
    raise exception 'the GPP header has type 3' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  select coalesce(jsonb_agg(s order by n), '[]'::jsonb) into v_sections
  from unnest(string_to_array(gpp_string, '~')) with ordinality as t(s, n)
  where n > 1;
  return jsonb_build_object(
    'type', substring(v_bits from 1 for 6)::bit(6)::int,
    'version', substring(v_bits from 7 for 6)::bit(6)::int,
    'sections', v_sections
  );
end;
$$;
revoke execute on function "better_supabase"."parse_gpp_string"(text) from public, anon, authenticated;

-- Records a signal for record subject_type/subject_id as consent evidence.
-- kind gpc: value is the Sec-GPC header value, 1, and purpose_keys names the
-- purposes it opts out of; each gets a refused consent. kind tcf or gpp: value
-- is the string, parsed and kept; consent_id optionally ties it to a consent
-- of the same record. The raw value is kept either way.
create or replace function "better_supabase"."record_consent_signal"(
  subject_type text,
  subject_id text,
  kind text,
  value text,
  purpose_keys text[] default '{}',
  consent_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_value text := trim(coalesce(record_consent_signal.value, ''));
  v_keys text[] := coalesce(record_consent_signal.purpose_keys, '{}');
  v_parsed jsonb;
  v_key text;
  v_ids uuid[] := '{}';
  v_decision jsonb;
  v_row "better_supabase"."consent_signals";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent_signal.subject_type, record_consent_signal.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record a consent signal for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if record_consent_signal.kind is null or record_consent_signal.kind not in ('gpc', 'tcf', 'gpp') then
    raise exception 'kind is gpc, tcf or gpp' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if length(v_value) not between 1 and 8192 then
    raise exception 'value is 1 to 8192 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if record_consent_signal.kind = 'gpc' then
    if v_value <> '1' then
      raise exception 'the Sec-GPC header is 1 when the person opts out' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if cardinality(v_keys) = 0 then
      raise exception 'purpose_keys names the purposes the signal opts out of' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if record_consent_signal.consent_id is not null then
      raise exception 'a Sec-GPC signal creates its own consents' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := jsonb_build_object('header', 'Sec-GPC', 'optOut', true, 'purposeKeys', to_jsonb(v_keys));
    foreach v_key in array v_keys loop
      v_decision := "better_supabase"."record_consent"(record_consent_signal.subject_type, record_consent_signal.subject_id, v_key, 'refused');
      v_ids := v_ids || (v_decision ->> 'id')::uuid;
    end loop;
  else
    if cardinality(v_keys) > 0 then
      raise exception 'purpose_keys applies to a Sec-GPC signal only' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := case record_consent_signal.kind
      when 'tcf' then "better_supabase"."parse_tc_string"(v_value)
      else "better_supabase"."parse_gpp_string"(v_value)
    end;
    if record_consent_signal.consent_id is not null then
      if not exists (
        select 1 from "better_supabase"."consents" x
        where x."id" = record_consent_signal.consent_id and x."tenant_id" = v_tenant
          and x."subject_type" = record_consent_signal.subject_type and x."subject_id" = record_consent_signal.subject_id
      ) then
        raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
      end if;
      v_ids := array[record_consent_signal.consent_id];
    end if;
  end if;
  insert into "better_supabase"."consent_signals" ("tenant_id", "subject_type", "subject_id", "kind", "raw", "parsed", "consent_ids", "created_by")
  values (v_tenant, record_consent_signal.subject_type, record_consent_signal.subject_id, record_consent_signal.kind, v_value, v_parsed, v_ids, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'kind', v_row."kind", 'raw', v_row."raw", 'parsed', v_row."parsed", 'consentIds', to_jsonb(v_row."consent_ids"), 'receivedAt', v_row."received_at");
end;
$$;
revoke execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) from public, anon;
grant execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) to authenticated, service_role;

-- The signals recorded for a record, the newest first.
create or replace function "better_supabase"."list_consent_signals"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_signals.subject_type, list_consent_signals.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent signals of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'kind', x."kind", 'raw', x."raw", 'parsed', x."parsed", 'consentIds', to_jsonb(x."consent_ids"), 'receivedAt', x."received_at") order by x."received_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_signals" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_signals.subject_type and x."subject_id" = list_consent_signals.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_signals"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_signals"(text, text) to authenticated, service_role;

-- Issues the receipt for a consent decision: who, what, when, on which
-- purpose version and with which evidence, plus the SHA-256 of its text. The
-- same consent and status give the same receipt back; a withdrawal is a
-- second receipt.
create or replace function "better_supabase"."issue_consent_receipt"(consent_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_receipt "better_supabase"."consent_receipts";
  v_id uuid := gen_random_uuid();
  v_issued timestamptz := now();
  v_doc jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = issue_consent_receipt.consent_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  select * into v_receipt from "better_supabase"."consent_receipts" x where x."consent_id" = v_row."id" and x."status" = v_row."status";
  if found then
    return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  v_doc := jsonb_build_object(
    'format', 'better-supabase/consent-receipt@1',
    'receiptId', v_id,
    'issuedAt', v_issued,
    'organizationId', v_row."tenant_id",
    'subject', jsonb_build_object('type', v_row."subject_type", 'id', v_row."subject_id"),
    'purpose', jsonb_build_object('key', v_purpose."key", 'title', v_purpose."title", 'version', v_purpose."version", 'legalBasis', v_purpose."legal_basis"),
    'consent', jsonb_build_object('id', v_row."id", 'status', v_row."status", 'givenBy', v_row."given_by", 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'scope', coalesce(v_row."scope", '{}'::jsonb)),
    'evidence', jsonb_build_object(
      'signatureId', v_row."signature_id",
      'submissionId', v_row."submission_id",
      'attachmentId', v_row."attachment_id",
      'signals', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'receivedAt', y."received_at") order by y."received_at", y."id"), '[]'::jsonb) from "better_supabase"."consent_signals" y where v_row."id" = any(y."consent_ids"))
    )
  );
  insert into "better_supabase"."consent_receipts" ("id", "tenant_id", "subject_type", "subject_id", "consent_id", "status", "receipt", "digest", "issued_at")
  values (v_id, v_row."tenant_id", v_row."subject_type", v_row."subject_id", v_row."id", v_row."status", v_doc, encode(sha256(convert_to(v_doc::text, 'UTF8')), 'hex'), v_issued)
  returning * into v_receipt;
  null;
  return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
end;
$$;
revoke execute on function "better_supabase"."issue_consent_receipt"(uuid) from public, anon;
grant execute on function "better_supabase"."issue_consent_receipt"(uuid) to authenticated, service_role;

-- The receipts of a record's consents, the newest first.
create or replace function "better_supabase"."list_consent_receipts"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_receipts.subject_type, list_consent_receipts.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent receipts of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg((x."receipt" || jsonb_build_object('digest', x."digest")) order by x."issued_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_receipts" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_receipts.subject_type and x."subject_id" = list_consent_receipts.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_receipts"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_receipts"(text, text) to authenticated, service_role;


-- Whether a send for purpose_key to record subject_type/subject_id of tenant
-- has to wait: the purpose is a current purpose of the organization (or a
-- system purpose) whose lawful basis is consent, and no consent is in force.
-- False for an unknown or archived purpose and for any other lawful basis.
-- Called by the sends of other blocks, so it is not part of the Data API.
create or replace function "better_supabase"."consent_missing"(tenant uuid, subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_purpose uuid;
  v_basis text;
begin
  if purpose_key is null or tenant is null then
    return false;
  end if;
  select x."id", x."legal_basis"::text into v_purpose, v_basis from "better_supabase"."consent_purposes" x
  where x."key" = purpose_key
    and (x."tenant_id" = tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if v_purpose is null or v_basis <> 'consent' then
    return false;
  end if;
  return not exists (
    select 1 from "better_supabase"."consents" x
    where x."tenant_id" = tenant and x."purpose_id" = v_purpose
      and x."subject_type" = subject_type and x."subject_id" = subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_missing"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."consent_missing"(uuid, text, text, text) to service_role;

-- Whether a send for purpose_key to record subject_type/subject_id has to wait
-- for consent (see consent_missing). True for a caller who can't read the
-- record's consents, so a gate never opens by mistake.
create or replace function "better_supabase"."requires_consent"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(requires_consent.subject_type, requires_consent.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return true;
  end if;
  return "better_supabase"."consent_missing"(v_tenant, subject_type, subject_id, purpose_key);
end;
$$;
revoke execute on function "better_supabase"."requires_consent"(text, text, text) from public, anon;
grant execute on function "better_supabase"."requires_consent"(text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."consent_purposes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_purposes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_purposes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_purposes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("grantor_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_signals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("created_by" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_signals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_signals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_signals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_receipts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_receipts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_receipts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_receipts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."consent_purposes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block-data consents
-- @bsb-hash sha256:75bbd3251d7271aedc139089507b6011d9694a53e34c5e5b8cc42ccd7a84baf2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('consents', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block consents@3 managed
-- @bsb-hash sha256:8c09d2d95c979ac92d7bd7db8ef8dbdaa8c9d357d938954a98fabdb20dd43a05
-- Consent per record and purpose: the purposes an organization asks consent for with their lawful basis and version, each decision with who made it (the person or a representative) and its signature, form or file as evidence, withdrawals and expiry. consent_active() answers whether processing may go ahead.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Consent per record and purpose: what an organization asks consent for, each
-- decision with who made it and its evidence, withdrawals and expiry.
create table "better_supabase"."consent_purposes" (
  "id" uuid primary key default gen_random_uuid(),
  -- Null for a system purpose every organization uses.
  "tenant_id" uuid,
  "key" text not null constraint bsb_consent_purposes_key_check check ("key" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "title" text not null constraint bsb_consent_purposes_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_consent_purposes_description_check check ("description" is null or length("description") <= 4000),
  "legal_basis" text not null default 'consent' constraint bsb_consent_purposes_legal_basis_check check ("legal_basis" in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest')),
  "version" text not null default '1' constraint bsb_consent_purposes_version_check check (length("version") >= 1 and length("version") <= 40),
  "requires_signature" boolean not null default false,
  "valid_months" integer constraint bsb_consent_purposes_valid_months_check check ("valid_months" is null or "valid_months" >= 1 and "valid_months" <= 1200),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "consent_purposes_key_idx" on "better_supabase"."consent_purposes" ("tenant_id", "key", "version") nulls not distinct;
alter table "better_supabase"."consent_purposes" enable row level security;
revoke all on "better_supabase"."consent_purposes" from public, anon, authenticated;
grant select on "better_supabase"."consent_purposes" to authenticated;
grant all on "better_supabase"."consent_purposes" to service_role;
create policy bsb_consent_purposes_read on "better_supabase"."consent_purposes"
  for select to authenticated
  using ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())));
create table "better_supabase"."consents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "purpose_id" uuid not null references "better_supabase"."consent_purposes" ("id") on delete restrict,
  "subject_type" text not null,
  "subject_id" text not null,
  "given_by" text not null default 'self' constraint bsb_consents_given_by_check check ("given_by" in ('self', 'representative')),
  -- The contact person who decided for the record, when a representative did.
  "given_by_contact_id" uuid,
  "grantor_id" uuid,
  "status" text not null constraint bsb_consents_status_check check ("status" in ('granted', 'refused', 'withdrawn', 'expired')),
  "scope" jsonb not null default '{}'::jsonb constraint bsb_consents_scope_check check (jsonb_typeof("scope") = 'object'),
  -- When the decision was made, for a refusal too.
  "granted_at" timestamptz not null default now(),
  "expires_at" timestamptz,
  "withdrawn_at" timestamptz,
  "withdrawn_reason" text constraint bsb_consents_withdrawn_reason_check check ("withdrawn_reason" is null or length("withdrawn_reason") <= 1000),
  "signature_id" uuid,
  "submission_id" uuid,
  "attachment_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_consents_check check ("given_by" <> 'representative' or "given_by_contact_id" is not null),
  constraint bsb_consents_check1 check ("status" <> 'withdrawn' or "withdrawn_at" is not null)
);
-- One grant in force per record and purpose version.
create unique index "consents_granted_idx" on "better_supabase"."consents" ("subject_type", "subject_id", "purpose_id") where "status" = 'granted';
create index "consents_subject_idx" on "better_supabase"."consents" ("tenant_id", "subject_type", "subject_id", "created_at" desc);
create index "consents_purpose_idx" on "better_supabase"."consents" ("purpose_id");
create index "consents_expiry_idx" on "better_supabase"."consents" ("expires_at") where "status" = 'granted' and "expires_at" is not null;
alter table "better_supabase"."consents" enable row level security;
revoke all on "better_supabase"."consents" from public, anon, authenticated;
grant select on "better_supabase"."consents" to authenticated;
grant all on "better_supabase"."consents" to service_role;
create policy bsb_consents_read on "better_supabase"."consents"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and coalesce("better_supabase"."can_subject"("better_supabase"."consents"."subject_type", "better_supabase"."consents"."subject_id", 'read'), false)) or "grantor_id" = (select auth.uid()));


-- A signal a browser or consent platform sent for a record: the Sec-GPC header,
-- an IAB TCF v2.2 TC string or a GPP string, with what was parsed from it.
create table "better_supabase"."consent_signals" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "kind" text not null constraint bsb_consent_signals_kind_check check ("kind" in ('gpc', 'tcf', 'gpp')),
  "raw" text not null constraint bsb_consent_signals_raw_check check (length("raw") >= 1 and length("raw") <= 8192),
  "parsed" jsonb not null default '{}'::jsonb constraint bsb_consent_signals_parsed_check check (jsonb_typeof("parsed") = 'object'),
  "consent_ids" uuid[] not null default '{}',
  "created_by" uuid,
  "received_at" timestamptz not null default now()
);
create index "consent_signals_subject_idx" on "better_supabase"."consent_signals" ("tenant_id", "subject_type", "subject_id", "received_at" desc);
alter table "better_supabase"."consent_signals" enable row level security;
revoke all on "better_supabase"."consent_signals" from public, anon, authenticated;
grant select on "better_supabase"."consent_signals" to authenticated;
grant all on "better_supabase"."consent_signals" to service_role;
create policy bsb_consent_signals_read on "better_supabase"."consent_signals"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read')) or "created_by" = (select auth.uid()));

-- A receipt for one consent decision: the document handed to the person, with
-- the SHA-256 of its text. One receipt per consent and status, never changed.
create table "better_supabase"."consent_receipts" (
  "id" uuid primary key,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "consent_id" uuid not null references "better_supabase"."consents" ("id") on delete cascade,
  "status" text not null,
  "receipt" jsonb not null constraint bsb_consent_receipts_receipt_check check (jsonb_typeof("receipt") = 'object'),
  "digest" text not null constraint bsb_consent_receipts_digest_check check ("digest" ~ '^[0-9a-f]{64}$'),
  "issued_at" timestamptz not null default now(),
  unique ("consent_id", "status")
);
create index "consent_receipts_tenant_idx" on "better_supabase"."consent_receipts" ("tenant_id", "issued_at" desc);
alter table "better_supabase"."consent_receipts" enable row level security;
revoke all on "better_supabase"."consent_receipts" from public, anon, authenticated;
grant select on "better_supabase"."consent_receipts" to authenticated;
grant all on "better_supabase"."consent_receipts" to service_role;
create policy bsb_consent_receipts_read on "better_supabase"."consent_receipts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- Creates or changes the purpose with key and version: what the organization
-- asks consent for, its lawful basis, whether it takes a signature and how many
-- months a consent lasts. A null tenant saves a system purpose every
-- organization uses, which takes the service role.
create or replace function "better_supabase"."upsert_consent_purpose"(
  tenant uuid,
  key text,
  title text,
  version text default '1',
  description text default null,
  legal_basis text default 'consent',
  requires_signature boolean default false,
  valid_months integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
  v_key text := lower(trim(upsert_consent_purpose.key));
  v_title text := trim(upsert_consent_purpose.title);
  v_version text := coalesce(nullif(trim(upsert_consent_purpose.version), ''), '1');
  v_description text := nullif(trim(upsert_consent_purpose.description), '');
  v_basis text := coalesce(upsert_consent_purpose.legal_basis, 'consent');
  v_signature boolean := coalesce(upsert_consent_purpose.requires_signature, false);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if upsert_consent_purpose.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'only the service role saves a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_consent_purpose.tenant is not null and coalesce(better_supabase.can('tenant', upsert_consent_purpose.tenant, 'consents.manage'), false))) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a purpose key is lowercase letters, digits, _, - and ., at most 63 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a purpose needs a title of 1 to 200 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_version) > 40 then
    raise exception 'a purpose version is at most 40 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_description) > 4000 then
    raise exception 'a purpose description is at most 4000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_basis not in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest') then
    raise exception 'legal_basis is one of consent, contract, legal_obligation, vital_interest, public_task and legitimate_interest' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if upsert_consent_purpose.valid_months is not null and upsert_consent_purpose.valid_months not between 1 and 1200 then
    raise exception 'valid_months is between 1 and 1200' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x
  where (x."tenant_id" = upsert_consent_purpose.tenant or (x."tenant_id" is null and upsert_consent_purpose.tenant is null))
    and x."key" = v_key and x."version" = v_version
  for update;
  if found then
    if v_row."archived_at" is not null then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    update "better_supabase"."consent_purposes" x set
      "title" = v_title,
    "description" = v_description,
      "legal_basis" = v_basis,
      "requires_signature" = v_signature,
    "updated_at" = now(),
      "valid_months" = upsert_consent_purpose.valid_months
    where x."id" = v_row."id"
    returning * into v_row;
    perform "better_supabase".emit_event(
    'consent_purpose.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'purposeId', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'consent-purposes/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  perform better_supabase.audit_event(
    event_type => 'consent_purpose.updated',
    category => 'data',
    target_type => 'consent_purpose',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'changed a consent purpose',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'purposeId', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  else
    insert into "better_supabase"."consent_purposes" ("tenant_id", "key", "title", "description", "legal_basis", "version", "requires_signature", "valid_months")
    values (upsert_consent_purpose.tenant, v_key, v_title, v_description, v_basis, v_version, v_signature, upsert_consent_purpose.valid_months)
    returning * into v_row;
    perform "better_supabase".emit_event(
    'consent_purpose.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'purposeId', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'consent-purposes/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  perform better_supabase.audit_event(
    event_type => 'consent_purpose.created',
    category => 'data',
    target_type => 'consent_purpose',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'created a consent purpose',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'purposeId', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) from public, anon;
grant execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) to authenticated, service_role;

-- Archives a purpose: no new consent can be recorded for it, and the consents
-- already given stay as they are.
create or replace function "better_supabase"."archive_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = archive_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role archives a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'consent_purpose.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'purposeId', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'consent-purposes/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  perform better_supabase.audit_event(
    event_type => 'consent_purpose.updated',
    category => 'data',
    target_type => 'consent_purpose',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'archived a consent purpose',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'purposeId', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_consent_purpose"(uuid) to authenticated, service_role;

-- Restores an archived purpose: new consents can be recorded for it again.
create or replace function "better_supabase"."restore_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = restore_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role restores a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = null
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'consent_purpose.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'purposeId', v_row."id", 'key', v_row."key", 'version', v_row."version"),
    'consent-purposes/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  perform better_supabase.audit_event(
    event_type => 'consent_purpose.updated',
    category => 'data',
    target_type => 'consent_purpose',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'restored a consent purpose',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'purposeId', v_row."id", 'key', v_row."key", 'version', v_row."version")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_consent_purpose"(uuid) to authenticated, service_role;

-- The purposes an organization asks consent for: its own and the system ones,
-- by key, the newest version first.
create or replace function "better_supabase"."list_consent_purposes"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key", x."created_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_purposes" x
    where (x."tenant_id" = list_consent_purposes.tenant or x."tenant_id" is null)
      and (coalesce(list_consent_purposes.include_archived, false) or x."archived_at" is null)
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) to authenticated, service_role;

-- The purposes as a keyset page: the organization's own and the system ones, by key, the newest version first (ADR 1077). filters is { key, legalBasis (each a value or a list), archived, search (key and title), sort (key, createdAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_consent_purposes"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_consent_purposes.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or page_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('legalBasis') then
      raise exception 'facet is one of legalBasis' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'legalBasis' then (x."legal_basis"::text)::text end) as v
      from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'createdAt') then
    raise exception 'sort is one of key, createdAt' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) to authenticated, service_role;

-- One purpose, or a not-found error. Any member of the organization reads its own and the system purposes.
create or replace function "better_supabase"."get_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes"%rowtype;
begin
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = get_consent_purpose.purpose_id;
  if not found then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."get_consent_purpose"(uuid) to authenticated, service_role;

-- Records a decision on a purpose for record subject_type/subject_id: status
-- granted or refused. A representative names the contact who decided. The
-- decision ends the grant it replaces. evidence is { signatureId,
-- submissionId, attachmentId }; a purpose that requires a signature needs
-- signatureId to grant.
create or replace function "better_supabase"."record_consent"(
  subject_type text,
  subject_id text,
  purpose_key text,
  status text,
  given_by text default 'self',
  given_by_contact_id uuid default null,
  expires_at timestamptz default null,
  scope jsonb default '{}'::jsonb,
  evidence jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_purpose "better_supabase"."consent_purposes";
  v_row "better_supabase"."consents";
  v_given_by text := coalesce(record_consent.given_by, 'self');
  v_contact uuid := record_consent.given_by_contact_id;
  v_scope jsonb := coalesce(record_consent.scope, '{}'::jsonb);
  v_evidence jsonb := coalesce(record_consent.evidence, '{}'::jsonb);
  v_until timestamptz := record_consent.expires_at;
  v_signature uuid;
  v_submission uuid;
  v_attachment uuid;
  v_representative uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_tenant := (null::text)::uuid;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))
      or ((v_tenant)::text, (record_consent.subject_type)::text, (record_consent.subject_id)::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = record_consent.subject_type and r."target_id" = (record_consent.subject_id)::text
        and r."data" ->> 'authority' = 'act'
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_tenant)::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
    raise exception 'not allowed to record consent for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))) then
    v_representative := (select r."source_id"::uuid from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = record_consent.subject_type and r."target_id" = (record_consent.subject_id)::text
        and r."data" ->> 'authority' = 'act'
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_tenant)::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      order by r."source_id" limit 1);
    if v_representative is not null then
      v_given_by := 'representative';
      v_contact := v_representative;
    else
      v_given_by := 'self';
      v_contact := null;
    end if;
  end if;
  if record_consent.status is null or record_consent.status not in ('granted', 'refused') then
    raise exception 'status is granted or refused; withdraw_consent withdraws a consent' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  -- An agent may refuse or withdraw for the person, never agree for them.
  if record_consent.status = 'granted' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  if v_given_by not in ('self', 'representative') then
    raise exception 'given_by is self or representative' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'self' and v_contact is not null then
    raise exception 'only a representative''s consent names a contact' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'representative' then
    if v_contact is null then
      raise exception 'a representative''s consent names the contact who gave it' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    if not exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = record_consent.subject_type and r."target_id" = (record_consent.subject_id)::text
        and r."data" ->> 'authority' = 'act'
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and r."source_id" = (v_contact)::text) then
      raise exception 'the contact doesn''t represent this record with authority to act' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
  end if;
  if jsonb_typeof(v_scope) <> 'object' or jsonb_typeof(v_evidence) <> 'object' then
    raise exception 'scope and evidence are JSON objects' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = record_consent.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if not found then
    if exists (
      select 1 from "better_supabase"."consent_purposes" x
      where x."key" = record_consent.purpose_key and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    ) then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_evidence ? 'signatureId' and not pg_input_is_valid(v_evidence ->> 'signatureId', 'uuid') then
    raise exception 'evidence.signatureId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_signature := (v_evidence ->> 'signatureId')::uuid;
  if v_signature is not null and not exists (
    select 1 from "better_supabase"."signatures" x
    where x."id" = v_signature and x."tenant_id"::text = v_tenant::text
  ) then
    raise exception 'evidence.signatureId is not a signature of this organization' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_evidence ? 'submissionId' and not pg_input_is_valid(v_evidence ->> 'submissionId', 'uuid') then
    raise exception 'evidence.submissionId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_submission := (v_evidence ->> 'submissionId')::uuid;
  if v_submission is not null and not exists (
    select 1 from "better_supabase"."form_submissions" x
    where x."id" = v_submission and x."tenant_id"::text = v_tenant::text
  ) then
    raise exception 'evidence.submissionId is not a form submission of this organization' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_evidence ? 'attachmentId' and not pg_input_is_valid(v_evidence ->> 'attachmentId', 'uuid') then
    raise exception 'evidence.attachmentId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_attachment := (v_evidence ->> 'attachmentId')::uuid;
  if v_attachment is not null and not exists (
    select 1 from "better_supabase"."attachments" x
    where x."id" = v_attachment and x."tenant_id"::text = v_tenant::text
  ) then
    raise exception 'evidence.attachmentId is not an attachment of this organization' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if record_consent.status = 'granted' and v_purpose."requires_signature" and v_signature is null then
    raise exception 'this purpose needs a signature to grant consent' using errcode = '22023', hint = 'CONSENT_SIGNATURE_REQUIRED';
  end if;
  if record_consent.status = 'refused' then
    v_until := null;
  elsif v_until is null and v_purpose."valid_months" is not null then
    v_until := now() + make_interval(months => v_purpose."valid_months");
  end if;
  if v_until is not null and v_until <= now() then
    raise exception 'expires_at is in the past' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_record"(uuid, text, text, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid, $5::text)', v_hook::oid::regproc)
        using v_tenant, record_consent.subject_type, record_consent.subject_id, v_purpose."id", record_consent.status;
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(), "withdrawn_reason" = 'superseded'
  where x."subject_type" = record_consent.subject_type and x."subject_id" = record_consent.subject_id
    and x."tenant_id" = v_tenant and x."status" = 'granted'
    and x."purpose_id" in (
      select y."id" from "better_supabase"."consent_purposes" y
      where y."key" = v_purpose."key" and (y."tenant_id" = v_tenant or y."tenant_id" is null)
    );
  insert into "better_supabase"."consents" ("tenant_id", "purpose_id", "subject_type", "subject_id", "given_by", "given_by_contact_id", "grantor_id", "status", "scope", "expires_at", "signature_id", "submission_id", "attachment_id", "created_by")
  values (v_tenant, v_purpose."id", record_consent.subject_type, record_consent.subject_id, v_given_by, v_contact, auth.uid(), record_consent.status, v_scope, v_until, v_signature, v_submission, v_attachment, auth.uid())
  returning * into v_row;
  if record_consent.status = 'granted' then
    perform "better_supabase".emit_event(
    'consent.granted',
    jsonb_build_object('organizationId', v_row."tenant_id", 'consentId', v_row."id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'givenBy', v_row."given_by"),
    'consents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  perform better_supabase.audit_event(
    event_type => 'consent.granted',
    category => 'data',
    target_type => 'consent',
    record_id => v_row."id"::text,
    target_label => v_purpose."title",
    summary => 'recorded a consent',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'consentId', v_row."id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'givenBy', v_row."given_by")
  );
  else
    perform "better_supabase".emit_event(
    'consent.refused',
    jsonb_build_object('organizationId', v_row."tenant_id", 'consentId', v_row."id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'givenBy', v_row."given_by"),
    'consents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  perform better_supabase.audit_event(
    event_type => 'consent.refused',
    category => 'data',
    target_type => 'consent',
    record_id => v_row."id"::text,
    target_label => v_purpose."title",
    summary => 'recorded a refused consent',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'consentId', v_row."id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'givenBy', v_row."given_by")
  );
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a granted consent. The service role, members with
-- consents.record who read the record, the record's own guest, a
-- representative with authority to act and whoever recorded it may withdraw.
create or replace function "better_supabase"."withdraw_consent"(consent_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_reason text := nullif(trim(withdraw_consent.reason), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = withdraw_consent.consent_id for update;
  if not found then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.record'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or ((v_row."tenant_id")::text, (v_row."subject_type")::text, (v_row."subject_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_row."tenant_id")::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = v_row."subject_type" and r."target_id" = (v_row."subject_id")::text
        and r."data" ->> 'authority' = 'act'
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_row."tenant_id")::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) or coalesce(v_row."grantor_id" = auth.uid(), false)) then
    if (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or ((v_row."tenant_id")::text, (v_row."subject_type")::text, (v_row."subject_id")::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
      or ((v_row."tenant_id")::text, (v_row."subject_type")::text, (v_row."subject_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_row."tenant_id")::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = v_row."subject_type" and r."target_id" = (v_row."subject_id")::text
        and r."data" ->> 'authority' in ('inform', 'act')
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_row."tenant_id")::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
      raise exception 'not allowed to withdraw this consent' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if v_row."status" = 'withdrawn' then
    raise exception 'the consent is already withdrawn' using errcode = '22023', hint = 'CONSENT_ALREADY_WITHDRAWN';
  end if;
  if v_row."status" <> 'granted' then
    raise exception 'only a granted consent can be withdrawn' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(),
    "withdrawn_reason" = v_reason
  where x."id" = v_row."id"
  returning * into v_row;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  perform "better_supabase".emit_event(
    'consent.withdrawn',
    jsonb_build_object('organizationId', v_row."tenant_id", 'consentId', v_row."id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'givenBy', v_row."given_by"),
    'consents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  perform better_supabase.audit_event(
    event_type => 'consent.withdrawn',
    category => 'data',
    target_type => 'consent',
    record_id => v_row."id"::text,
    target_label => v_purpose."title",
    summary => 'withdrew a consent',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'consentId', v_row."id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'givenBy', v_row."given_by")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."withdraw_consent"(uuid, text) from public, anon;
grant execute on function "better_supabase"."withdraw_consent"(uuid, text) to authenticated, service_role;

-- Whether record subject_type/subject_id has a consent in force for the
-- current version of purpose_key: granted and not past expires_at. False for
-- a caller who can't read the record's consents.
create or replace function "better_supabase"."consent_active"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_purpose uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(consent_active.subject_type, consent_active.subject_id, 'read'), false))
      or ((v_tenant)::text, (consent_active.subject_type)::text, (consent_active.subject_id)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
      or ((v_tenant)::text, (consent_active.subject_type)::text, (consent_active.subject_id)::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = consent_active.subject_type and r."target_id" = (consent_active.subject_id)::text
        and r."data" ->> 'authority' in ('inform', 'act')
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_tenant)::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
    return false;
  end if;
  select x."id" into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = consent_active.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  return v_purpose is not null and exists (
    select 1 from "better_supabase"."consents" x
    where x."tenant_id" = v_tenant and x."purpose_id" = v_purpose
      and x."subject_type" = consent_active.subject_type and x."subject_id" = consent_active.subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_active"(text, text, text) from public, anon;
grant execute on function "better_supabase"."consent_active"(text, text, text) to authenticated, service_role;

-- The consents of a record: the latest decision per purpose key, or with
-- include_history every decision, the newest first.
create or replace function "better_supabase"."list_consents"(subject_type text, subject_id text, include_history boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consents.subject_type, list_consents.subject_id, 'read'), false))
      or ((v_tenant)::text, (list_consents.subject_type)::text, (list_consents.subject_id)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
      or ((v_tenant)::text, (list_consents.subject_type)::text, (list_consents.subject_id)::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = list_consents.subject_type and r."target_id" = (list_consents.subject_id)::text
        and r."data" ->> 'authority' in ('inform', 'act')
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_tenant)::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
    raise exception 'not allowed to read the consents of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(l.item order by l.key, l.created desc, l.id), '[]'::jsonb)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'purposeId', x."purpose_id", 'purposeKey', y."key", 'purposeTitle', y."title", 'purposeVersion', y."version", 'legalBasis', y."legal_basis", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'givenBy', x."given_by", 'givenByContactId', x."given_by_contact_id", 'givenByUserId', x."grantor_id", 'status', x."status", 'scope', coalesce(x."scope", '{}'::jsonb), 'grantedAt', x."granted_at", 'validUntil', x."expires_at", 'withdrawnAt', x."withdrawn_at", 'withdrawnReason', x."withdrawn_reason", 'signatureId', x."signature_id", 'submissionId', x."submission_id", 'attachmentId', x."attachment_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'active', (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))) as item, y."key" as key, x."created_at" as created, x."id" as id,
        row_number() over (partition by y."key" order by x."created_at" desc, x."id" desc) as n
      from "better_supabase"."consents" x
      join "better_supabase"."consent_purposes" y on y."id" = x."purpose_id"
      where x."tenant_id" = v_tenant
        and x."subject_type" = list_consents.subject_type and x."subject_id" = list_consents.subject_id
    ) l
    where coalesce(list_consents.include_history, false) or l.n = 1
  );
end;
$$;
revoke execute on function "better_supabase"."list_consents"(text, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_consents"(text, text, boolean) to authenticated, service_role;

-- Marks every granted consent past expires_at expired and records
-- consent.expired for each. Run it on a schedule; returns how many expired.
create or replace function "better_supabase"."expire_consents"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_count integer := 0;
begin
  for v_row in
    update "better_supabase"."consents" x set "status" = 'expired'
    where x."status" = 'granted' and x."expires_at" <= now()
    returning x.*
  loop
    select * into v_purpose from "better_supabase"."consent_purposes" y where y."id" = v_row."purpose_id";
    perform "better_supabase".emit_event(
    'consent.expired',
    jsonb_build_object('organizationId', v_row."tenant_id", 'consentId', v_row."id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'givenBy', v_row."given_by"),
    'consents/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  perform better_supabase.audit_event(
    event_type => 'consent.expired',
    category => 'data',
    target_type => 'consent',
    record_id => v_row."id"::text,
    target_label => v_purpose."title",
    summary => 'a consent expired',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'consentId', v_row."id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'status', v_row."status", 'givenBy', v_row."given_by")
  );
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_consents"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_consents"() to service_role;

-- Parses the core and Disclosed Vendors segments of an IAB TCF v2 TC string.
create or replace function "better_supabase"."parse_tc_string"(tc_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_core text := split_part(coalesce(tc_string, ''), '.', 1);
  v_bits text := '';
  v_segment text;
  v_vendors varbit;
  v_max integer;
  v_at integer;
  v_first integer;
  v_last integer;
  v_ranges int4multirange;
  i integer;
begin
  if v_core !~ '^[A-Za-z0-9_-]{36,}$' then
    raise exception 'a TC string is base64url text of at least 36 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_core) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_core, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 213 then
    raise exception 'the TC string is shorter than a core segment' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if substring(v_bits from 1 for 6)::bit(6)::bigint <> 2 then
    raise exception 'only TCF v2 TC strings are supported' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- TCF v2.2 is policy version 4; the IAB stopped accepting earlier strings.
  if substring(v_bits from 133 for 6)::bit(6)::bigint < 4 then
    raise exception 'the TC string is older than TCF v2.2 (policy version 4)' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- The other segments follow in any order; the first 3 bits are the type, and
  -- 1 is Disclosed Vendors. TCF v2.3 made that segment mandatory.
  foreach v_segment in array (string_to_array(tc_string, '.'))[2:] loop
    if v_segment !~ '^[A-Za-z0-9_-]+$' then
      raise exception 'a TC string segment is base64url text' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    continue when (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', left(v_segment, 1)) - 1) >> 3 <> 1;
    select string_agg((strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', c) - 1)::bit(6)::text, '' order by n)::varbit into v_vendors
    from string_to_table(v_segment, null) with ordinality as t(c, n);
    if length(v_vendors) < 20 then
      raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_max := substring(v_vendors from 4 for 16)::bit(16)::integer;
    if get_bit(v_vendors, 19) = 0 then
      if length(v_vendors) < 20 + v_max then
        raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
      end if;
      select range_agg(int4range(k, k, '[]')) into v_ranges
      from generate_series(1, v_max) k where get_bit(v_vendors, 19 + k) = 1;
    else
      v_at := 33;
      for i in 1 .. substring(v_vendors from 21 for 12)::bit(12)::integer loop
        if length(v_vendors) < v_at + 16 then
          raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_first := substring(v_vendors from v_at + 1 for 16)::bit(16)::integer;
        v_last := v_first;
        if get_bit(v_vendors, v_at - 1) = 1 then
          if length(v_vendors) < v_at + 32 then
            raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
          end if;
          v_last := substring(v_vendors from v_at + 17 for 16)::bit(16)::integer;
          v_at := v_at + 16;
        end if;
        v_at := v_at + 17;
        if v_first < 1 or v_last < v_first then
          raise exception 'a Disclosed Vendors range starts after it ends' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_ranges := coalesce(v_ranges, '{}') + int4multirange(int4range(v_first, v_last, '[]'));
      end loop;
    end if;
    v_ranges := coalesce(v_ranges, '{}');
  end loop;
  return jsonb_build_object(
    'version', substring(v_bits from 1 for 6)::bit(6)::bigint,
    'created', to_jsonb(to_timestamp(substring(v_bits from 7 for 36)::bit(36)::bigint / 10.0)),
    'lastUpdated', to_jsonb(to_timestamp(substring(v_bits from 43 for 36)::bit(36)::bigint / 10.0)),
    'cmpId', substring(v_bits from 79 for 12)::bit(12)::bigint,
    'cmpVersion', substring(v_bits from 91 for 12)::bit(12)::bigint,
    'consentScreen', substring(v_bits from 103 for 6)::bit(6)::bigint,
    'consentLanguage', chr(65 + (substring(v_bits from 109 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 115 for 6)::bit(6)::int)),
    'vendorListVersion', substring(v_bits from 121 for 12)::bit(12)::bigint,
    'tcfPolicyVersion', substring(v_bits from 133 for 6)::bit(6)::bigint,
    'tcfV22', substring(v_bits from 133 for 6)::bit(6)::bigint >= 4,
    'isServiceSpecific', substring(v_bits from 139 for 1) = '1',
    'useNonStandardTexts', substring(v_bits from 140 for 1) = '1',
    'specialFeatureOptIns', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 12) k where substring(v_bits from 140 + k for 1) = '1'),
    'purposesConsent', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 152 + k for 1) = '1'),
    'purposesLiTransparency', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 176 + k for 1) = '1'),
    'purposeOneTreatment', substring(v_bits from 201 for 1) = '1',
    'publisherCc', chr(65 + (substring(v_bits from 202 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 208 for 6)::bit(6)::int)),
    'disclosedVendors', case when v_ranges is not null then (
      select coalesce(jsonb_agg(jsonb_build_array(lower(r), upper(r) - 1) order by lower(r)), '[]'::jsonb) from unnest(v_ranges) r
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."parse_tc_string"(text) from public, anon, authenticated;

-- Reads the header of a GPP string and keeps its sections.
create or replace function "better_supabase"."parse_gpp_string"(gpp_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_header text := split_part(coalesce(gpp_string, ''), '~', 1);
  v_bits text := '';
  i integer;
  v_sections jsonb;
begin
  if v_header !~ '^[A-Za-z0-9_-]{4,}$' then
    raise exception 'a GPP string starts with a base64url header' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_header) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_header, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 12 or substring(v_bits from 1 for 6)::bit(6)::int <> 3 then
    raise exception 'the GPP header has type 3' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  select coalesce(jsonb_agg(s order by n), '[]'::jsonb) into v_sections
  from unnest(string_to_array(gpp_string, '~')) with ordinality as t(s, n)
  where n > 1;
  return jsonb_build_object(
    'type', substring(v_bits from 1 for 6)::bit(6)::int,
    'version', substring(v_bits from 7 for 6)::bit(6)::int,
    'sections', v_sections
  );
end;
$$;
revoke execute on function "better_supabase"."parse_gpp_string"(text) from public, anon, authenticated;

-- Records a signal for record subject_type/subject_id as consent evidence.
-- kind gpc: value is the Sec-GPC header value, 1, and purpose_keys names the
-- purposes it opts out of; each gets a refused consent. kind tcf or gpp: value
-- is the string, parsed and kept; consent_id optionally ties it to a consent
-- of the same record. The raw value is kept either way.
create or replace function "better_supabase"."record_consent_signal"(
  subject_type text,
  subject_id text,
  kind text,
  value text,
  purpose_keys text[] default '{}',
  consent_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_value text := trim(coalesce(record_consent_signal.value, ''));
  v_keys text[] := coalesce(record_consent_signal.purpose_keys, '{}');
  v_parsed jsonb;
  v_key text;
  v_ids uuid[] := '{}';
  v_decision jsonb;
  v_row "better_supabase"."consent_signals";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent_signal.subject_type, record_consent_signal.subject_id, 'read'), false))
      or ((v_tenant)::text, (record_consent_signal.subject_type)::text, (record_consent_signal.subject_id)::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = record_consent_signal.subject_type and r."target_id" = (record_consent_signal.subject_id)::text
        and r."data" ->> 'authority' = 'act'
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_tenant)::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
    raise exception 'not allowed to record a consent signal for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if record_consent_signal.kind is null or record_consent_signal.kind not in ('gpc', 'tcf', 'gpp') then
    raise exception 'kind is gpc, tcf or gpp' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if length(v_value) not between 1 and 8192 then
    raise exception 'value is 1 to 8192 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if record_consent_signal.kind = 'gpc' then
    if v_value <> '1' then
      raise exception 'the Sec-GPC header is 1 when the person opts out' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if cardinality(v_keys) = 0 then
      raise exception 'purpose_keys names the purposes the signal opts out of' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if record_consent_signal.consent_id is not null then
      raise exception 'a Sec-GPC signal creates its own consents' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := jsonb_build_object('header', 'Sec-GPC', 'optOut', true, 'purposeKeys', to_jsonb(v_keys));
    foreach v_key in array v_keys loop
      v_decision := "better_supabase"."record_consent"(record_consent_signal.subject_type, record_consent_signal.subject_id, v_key, 'refused');
      v_ids := v_ids || (v_decision ->> 'id')::uuid;
    end loop;
  else
    if cardinality(v_keys) > 0 then
      raise exception 'purpose_keys applies to a Sec-GPC signal only' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := case record_consent_signal.kind
      when 'tcf' then "better_supabase"."parse_tc_string"(v_value)
      else "better_supabase"."parse_gpp_string"(v_value)
    end;
    if record_consent_signal.consent_id is not null then
      if not exists (
        select 1 from "better_supabase"."consents" x
        where x."id" = record_consent_signal.consent_id and x."tenant_id" = v_tenant
          and x."subject_type" = record_consent_signal.subject_type and x."subject_id" = record_consent_signal.subject_id
      ) then
        raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
      end if;
      v_ids := array[record_consent_signal.consent_id];
    end if;
  end if;
  insert into "better_supabase"."consent_signals" ("tenant_id", "subject_type", "subject_id", "kind", "raw", "parsed", "consent_ids", "created_by")
  values (v_tenant, record_consent_signal.subject_type, record_consent_signal.subject_id, record_consent_signal.kind, v_value, v_parsed, v_ids, auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event(
    'consent_signal.recorded',
    jsonb_build_object('organizationId', v_row."tenant_id", 'signalId', v_row."id", 'kind', v_row."kind", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"),
    'consent-signals/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'kind', v_row."kind", 'raw', v_row."raw", 'parsed', v_row."parsed", 'consentIds', to_jsonb(v_row."consent_ids"), 'receivedAt', v_row."received_at");
end;
$$;
revoke execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) from public, anon;
grant execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) to authenticated, service_role;

-- The signals recorded for a record, the newest first.
create or replace function "better_supabase"."list_consent_signals"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_signals.subject_type, list_consent_signals.subject_id, 'read'), false))
      or ((v_tenant)::text, (list_consent_signals.subject_type)::text, (list_consent_signals.subject_id)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
      or ((v_tenant)::text, (list_consent_signals.subject_type)::text, (list_consent_signals.subject_id)::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = list_consent_signals.subject_type and r."target_id" = (list_consent_signals.subject_id)::text
        and r."data" ->> 'authority' in ('inform', 'act')
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_tenant)::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
    raise exception 'not allowed to read the consent signals of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'kind', x."kind", 'raw', x."raw", 'parsed', x."parsed", 'consentIds', to_jsonb(x."consent_ids"), 'receivedAt', x."received_at") order by x."received_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_signals" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_signals.subject_type and x."subject_id" = list_consent_signals.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_signals"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_signals"(text, text) to authenticated, service_role;

-- Issues the receipt for a consent decision: who, what, when, on which
-- purpose version and with which evidence, plus the SHA-256 of its text. The
-- same consent and status give the same receipt back; a withdrawal is a
-- second receipt.
create or replace function "better_supabase"."issue_consent_receipt"(consent_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_receipt "better_supabase"."consent_receipts";
  v_id uuid := gen_random_uuid();
  v_issued timestamptz := now();
  v_doc jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = issue_consent_receipt.consent_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or ((v_row."tenant_id")::text, (v_row."subject_type")::text, (v_row."subject_id")::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
      or ((v_row."tenant_id")::text, (v_row."subject_type")::text, (v_row."subject_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_row."tenant_id")::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = v_row."subject_type" and r."target_id" = (v_row."subject_id")::text
        and r."data" ->> 'authority' in ('inform', 'act')
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_row."tenant_id")::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  select * into v_receipt from "better_supabase"."consent_receipts" x where x."consent_id" = v_row."id" and x."status" = v_row."status";
  if found then
    return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  v_doc := jsonb_build_object(
    'format', 'better-supabase/consent-receipt@1',
    'receiptId', v_id,
    'issuedAt', v_issued,
    'organizationId', v_row."tenant_id",
    'subject', jsonb_build_object('type', v_row."subject_type", 'id', v_row."subject_id"),
    'purpose', jsonb_build_object('key', v_purpose."key", 'title', v_purpose."title", 'version', v_purpose."version", 'legalBasis', v_purpose."legal_basis"),
    'consent', jsonb_build_object('id', v_row."id", 'status', v_row."status", 'givenBy', v_row."given_by", 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'scope', coalesce(v_row."scope", '{}'::jsonb)),
    'evidence', jsonb_build_object(
      'signatureId', v_row."signature_id",
      'submissionId', v_row."submission_id",
      'attachmentId', v_row."attachment_id",
      'signals', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'receivedAt', y."received_at") order by y."received_at", y."id"), '[]'::jsonb) from "better_supabase"."consent_signals" y where v_row."id" = any(y."consent_ids"))
    )
  );
  insert into "better_supabase"."consent_receipts" ("id", "tenant_id", "subject_type", "subject_id", "consent_id", "status", "receipt", "digest", "issued_at")
  values (v_id, v_row."tenant_id", v_row."subject_type", v_row."subject_id", v_row."id", v_row."status", v_doc, encode(sha256(convert_to(v_doc::text, 'UTF8')), 'hex'), v_issued)
  returning * into v_receipt;
  perform "better_supabase".emit_event(
    'consent_receipt.issued',
    jsonb_build_object('organizationId', v_receipt."tenant_id", 'receiptId', v_receipt."id", 'consentId', v_receipt."consent_id", 'status', v_receipt."status", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"),
    'consent-receipts/' || v_receipt."id"::text,
    (v_receipt."tenant_id")::text,
    null,
    'better-supabase/consents'
  );
  return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
end;
$$;
revoke execute on function "better_supabase"."issue_consent_receipt"(uuid) from public, anon;
grant execute on function "better_supabase"."issue_consent_receipt"(uuid) to authenticated, service_role;

-- The receipts of a record's consents, the newest first.
create or replace function "better_supabase"."list_consent_receipts"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_receipts.subject_type, list_consent_receipts.subject_id, 'read'), false))
      or ((v_tenant)::text, (list_consent_receipts.subject_type)::text, (list_consent_receipts.subject_id)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
      or ((v_tenant)::text, (list_consent_receipts.subject_type)::text, (list_consent_receipts.subject_id)::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = list_consent_receipts.subject_type and r."target_id" = (list_consent_receipts.subject_id)::text
        and r."data" ->> 'authority' in ('inform', 'act')
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_tenant)::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
    raise exception 'not allowed to read the consent receipts of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg((x."receipt" || jsonb_build_object('digest', x."digest")) order by x."issued_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_receipts" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_receipts.subject_type and x."subject_id" = list_consent_receipts.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_receipts"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_receipts"(text, text) to authenticated, service_role;


-- Whether a send for purpose_key to record subject_type/subject_id of tenant
-- has to wait: the purpose is a current purpose of the organization (or a
-- system purpose) whose lawful basis is consent, and no consent is in force.
-- False for an unknown or archived purpose and for any other lawful basis.
-- Called by the sends of other blocks, so it is not part of the Data API.
create or replace function "better_supabase"."consent_missing"(tenant uuid, subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_purpose uuid;
  v_basis text;
begin
  if purpose_key is null or tenant is null then
    return false;
  end if;
  select x."id", x."legal_basis"::text into v_purpose, v_basis from "better_supabase"."consent_purposes" x
  where x."key" = purpose_key
    and (x."tenant_id" = tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if v_purpose is null or v_basis <> 'consent' then
    return false;
  end if;
  return not exists (
    select 1 from "better_supabase"."consents" x
    where x."tenant_id" = tenant and x."purpose_id" = v_purpose
      and x."subject_type" = subject_type and x."subject_id" = subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_missing"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."consent_missing"(uuid, text, text, text) to service_role;

-- Whether a send for purpose_key to record subject_type/subject_id has to wait
-- for consent (see consent_missing). True for a caller who can't read the
-- record's consents, so a gate never opens by mistake.
create or replace function "better_supabase"."requires_consent"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(requires_consent.subject_type, requires_consent.subject_id, 'read'), false))
      or ((v_tenant)::text, (requires_consent.subject_type)::text, (requires_consent.subject_id)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)
      or ((v_tenant)::text, (requires_consent.subject_type)::text, (requires_consent.subject_id)::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g)
      or exists (select 1 from "better_supabase"."relations" r
      where r."kind" = 'represents' and r."source_type" = 'person'
        and r."tenant_id" = better_supabase.try_column_type((v_tenant)::text, (null::"better_supabase"."relations")."tenant_id")
        and r."target_type" = requires_consent.subject_type and r."target_id" = (requires_consent.subject_id)::text
        and r."data" ->> 'authority' in ('inform', 'act')
        and (case when r."data" ->> 'valid_from' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_from', 'date') then (r."data" ->> 'valid_from')::date <= current_date
      else false end) and (case when r."data" ->> 'valid_until' is null then true
      when pg_input_is_valid(r."data" ->> 'valid_until', 'date') then (r."data" ->> 'valid_until')::date >= current_date
      else false end)
        and ((v_tenant)::text, ('person')::text, (r."source_id")::text) in (select g.tenant, g.party_type, g.party_id from better_supabase.portal_parties() g))) then
    return true;
  end if;
  return "better_supabase"."consent_missing"(v_tenant, subject_type, subject_id, purpose_key);
end;
$$;
revoke execute on function "better_supabase"."requires_consent"(text, text, text) from public, anon;
grant execute on function "better_supabase"."requires_consent"(text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."consent_purposes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_purposes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_purposes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_purposes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("grantor_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_signals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("created_by" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_signals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_signals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_signals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_receipts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_receipts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_receipts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_receipts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."consent_purposes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.consents deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"consent","event_prefix":"consent"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.consent_purposes deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"consent_purpose","event_prefix":"consent_purpose","archive_column":"archived_at"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block-data consents
-- @bsb-hash sha256:27d49be5cdda34627a545e29cfe262e1684baa638d6ae3fe6c7ce16c16b662a5
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Consent purposes the installed blocks contribute (system purposes).
insert into "better_supabase"."consent_purposes" ("tenant_id", "key", "title", "legal_basis", "description")
values (null, 'notification_email', 'Notification email', 'consent', 'Notifications sent by email under a named consent purpose.')
on conflict do nothing;
insert into "better_supabase"."consent_purposes" ("tenant_id", "key", "title", "legal_basis", "description")
values (null, 'outreach_email', 'Outreach email', 'consent', 'Email steps of outreach sequences.')
on conflict do nothing;

insert into better_supabase.blocks (name, version, mode)
values ('consents', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block consents@3 managed
-- @bsb-hash sha256:d5fed371f2e5595942d8c6363d67db0012ee8aa4d771af3e67c4810eb351116b
-- Consent per record and purpose: the purposes an organization asks consent for with their lawful basis and version, each decision with who made it (the person or a representative) and its signature, form or file as evidence, withdrawals and expiry. consent_active() answers whether processing may go ahead.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Consent per record and purpose: what an organization asks consent for, each
-- decision with who made it and its evidence, withdrawals and expiry.
create table "app_private"."consent_purposes" (
  "id" uuid primary key default gen_random_uuid(),
  -- Null for a system purpose every organization uses.
  "tenant_id" uuid,
  "key" text not null constraint bsb_consent_purposes_key_check check ("key" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "title" text not null constraint bsb_consent_purposes_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_consent_purposes_description_check check ("description" is null or length("description") <= 4000),
  "legal_basis" text not null default 'consent' constraint bsb_consent_purposes_legal_basis_check check ("legal_basis" in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest')),
  "version" text not null default '1' constraint bsb_consent_purposes_version_check check (length("version") >= 1 and length("version") <= 40),
  "requires_signature" boolean not null default false,
  "valid_months" integer constraint bsb_consent_purposes_valid_months_check check ("valid_months" is null or "valid_months" >= 1 and "valid_months" <= 1200),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "consent_purposes_key_idx" on "app_private"."consent_purposes" ("tenant_id", "key", "version") nulls not distinct;
alter table "app_private"."consent_purposes" enable row level security;
revoke all on "app_private"."consent_purposes" from public, anon, authenticated;
grant select on "app_private"."consent_purposes" to authenticated;
grant all on "app_private"."consent_purposes" to service_role;
create policy bsb_consent_purposes_read on "app_private"."consent_purposes"
  for select to authenticated
  using ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())));
create table "app_private"."consents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "purpose_id" uuid not null references "app_private"."consent_purposes" ("id") on delete restrict,
  "subject_type" text not null,
  "subject_id" text not null,
  "given_by" text not null default 'self' constraint bsb_consents_given_by_check check ("given_by" in ('self', 'representative')),
  -- The contact person who decided for the record, when a representative did.
  "given_by_contact_id" uuid,
  "grantor_id" uuid,
  "status" text not null constraint bsb_consents_status_check check ("status" in ('granted', 'refused', 'withdrawn', 'expired')),
  "scope" jsonb not null default '{}'::jsonb constraint bsb_consents_scope_check check (jsonb_typeof("scope") = 'object'),
  -- When the decision was made, for a refusal too.
  "granted_at" timestamptz not null default now(),
  "expires_at" timestamptz,
  "withdrawn_at" timestamptz,
  "withdrawn_reason" text constraint bsb_consents_withdrawn_reason_check check ("withdrawn_reason" is null or length("withdrawn_reason") <= 1000),
  "signature_id" uuid,
  "submission_id" uuid,
  "attachment_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_consents_check check ("given_by" <> 'representative' or "given_by_contact_id" is not null),
  constraint bsb_consents_check1 check ("status" <> 'withdrawn' or "withdrawn_at" is not null)
);
-- One grant in force per record and purpose version.
create unique index "consents_granted_idx" on "app_private"."consents" ("subject_type", "subject_id", "purpose_id") where "status" = 'granted';
create index "consents_subject_idx" on "app_private"."consents" ("tenant_id", "subject_type", "subject_id", "created_at" desc);
create index "consents_purpose_idx" on "app_private"."consents" ("purpose_id");
create index "consents_expiry_idx" on "app_private"."consents" ("expires_at") where "status" = 'granted' and "expires_at" is not null;
alter table "app_private"."consents" enable row level security;
revoke all on "app_private"."consents" from public, anon, authenticated;
grant select on "app_private"."consents" to authenticated;
grant all on "app_private"."consents" to service_role;
create policy bsb_consents_read on "app_private"."consents"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and coalesce("better_supabase"."can_subject"("app_private"."consents"."subject_type", "app_private"."consents"."subject_id", 'read'), false)) or "grantor_id" = (select auth.uid()));


-- A signal a browser or consent platform sent for a record: the Sec-GPC header,
-- an IAB TCF v2.2 TC string or a GPP string, with what was parsed from it.
create table "app_private"."consent_signals" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "kind" text not null constraint bsb_consent_signals_kind_check check ("kind" in ('gpc', 'tcf', 'gpp')),
  "raw" text not null constraint bsb_consent_signals_raw_check check (length("raw") >= 1 and length("raw") <= 8192),
  "parsed" jsonb not null default '{}'::jsonb constraint bsb_consent_signals_parsed_check check (jsonb_typeof("parsed") = 'object'),
  "consent_ids" uuid[] not null default '{}',
  "created_by" uuid,
  "received_at" timestamptz not null default now()
);
create index "consent_signals_subject_idx" on "app_private"."consent_signals" ("tenant_id", "subject_type", "subject_id", "received_at" desc);
alter table "app_private"."consent_signals" enable row level security;
revoke all on "app_private"."consent_signals" from public, anon, authenticated;
grant select on "app_private"."consent_signals" to authenticated;
grant all on "app_private"."consent_signals" to service_role;
create policy bsb_consent_signals_read on "app_private"."consent_signals"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read')) or "created_by" = (select auth.uid()));

-- A receipt for one consent decision: the document handed to the person, with
-- the SHA-256 of its text. One receipt per consent and status, never changed.
create table "app_private"."consent_receipts" (
  "id" uuid primary key,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "consent_id" uuid not null references "app_private"."consents" ("id") on delete cascade,
  "status" text not null,
  "receipt" jsonb not null constraint bsb_consent_receipts_receipt_check check (jsonb_typeof("receipt") = 'object'),
  "digest" text not null constraint bsb_consent_receipts_digest_check check ("digest" ~ '^[0-9a-f]{64}$'),
  "issued_at" timestamptz not null default now(),
  unique ("consent_id", "status")
);
create index "consent_receipts_tenant_idx" on "app_private"."consent_receipts" ("tenant_id", "issued_at" desc);
alter table "app_private"."consent_receipts" enable row level security;
revoke all on "app_private"."consent_receipts" from public, anon, authenticated;
grant select on "app_private"."consent_receipts" to authenticated;
grant all on "app_private"."consent_receipts" to service_role;
create policy bsb_consent_receipts_read on "app_private"."consent_receipts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- Creates or changes the purpose with key and version: what the organization
-- asks consent for, its lawful basis, whether it takes a signature and how many
-- months a consent lasts. A null tenant saves a system purpose every
-- organization uses, which takes the service role.
create or replace function "app_private"."upsert_consent_purpose"(
  tenant uuid,
  key text,
  title text,
  version text default '1',
  description text default null,
  legal_basis text default 'consent',
  requires_signature boolean default false,
  valid_months integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."consent_purposes";
  v_key text := lower(trim(upsert_consent_purpose.key));
  v_title text := trim(upsert_consent_purpose.title);
  v_version text := coalesce(nullif(trim(upsert_consent_purpose.version), ''), '1');
  v_description text := nullif(trim(upsert_consent_purpose.description), '');
  v_basis text := coalesce(upsert_consent_purpose.legal_basis, 'consent');
  v_signature boolean := coalesce(upsert_consent_purpose.requires_signature, false);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if upsert_consent_purpose.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'only the service role saves a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_consent_purpose.tenant is not null and coalesce(better_supabase.can('tenant', upsert_consent_purpose.tenant, 'consents.manage'), false))) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a purpose key is lowercase letters, digits, _, - and ., at most 63 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a purpose needs a title of 1 to 200 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_version) > 40 then
    raise exception 'a purpose version is at most 40 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_description) > 4000 then
    raise exception 'a purpose description is at most 4000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_basis not in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest') then
    raise exception 'legal_basis is one of consent, contract, legal_obligation, vital_interest, public_task and legitimate_interest' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if upsert_consent_purpose.valid_months is not null and upsert_consent_purpose.valid_months not between 1 and 1200 then
    raise exception 'valid_months is between 1 and 1200' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_row from "app_private"."consent_purposes" x
  where (x."tenant_id" = upsert_consent_purpose.tenant or (x."tenant_id" is null and upsert_consent_purpose.tenant is null))
    and x."key" = v_key and x."version" = v_version
  for update;
  if found then
    if v_row."archived_at" is not null then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    update "app_private"."consent_purposes" x set
      "title" = v_title,
    "description" = v_description,
      "legal_basis" = v_basis,
      "requires_signature" = v_signature,
    "updated_at" = now(),
      "valid_months" = upsert_consent_purpose.valid_months
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "app_private"."consent_purposes" ("tenant_id", "key", "title", "description", "legal_basis", "version", "requires_signature", "valid_months")
    values (upsert_consent_purpose.tenant, v_key, v_title, v_description, v_basis, v_version, v_signature, upsert_consent_purpose.valid_months)
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) from public, anon;
grant execute on function "app_private"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) to authenticated, service_role;

-- Archives a purpose: no new consent can be recorded for it, and the consents
-- already given stay as they are.
create or replace function "app_private"."archive_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."consent_purposes" x where x."id" = archive_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role archives a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "app_private"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."archive_consent_purpose"(uuid) from public, anon;
grant execute on function "app_private"."archive_consent_purpose"(uuid) to authenticated, service_role;

-- Restores an archived purpose: new consents can be recorded for it again.
create or replace function "app_private"."restore_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."consent_purposes" x where x."id" = restore_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role restores a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "app_private"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = null
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."restore_consent_purpose"(uuid) from public, anon;
grant execute on function "app_private"."restore_consent_purpose"(uuid) to authenticated, service_role;

-- The purposes an organization asks consent for: its own and the system ones,
-- by key, the newest version first.
create or replace function "app_private"."list_consent_purposes"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key", x."created_at" desc, x."id"), '[]'::jsonb)
    from "app_private"."consent_purposes" x
    where (x."tenant_id" = list_consent_purposes.tenant or x."tenant_id" is null)
      and (coalesce(list_consent_purposes.include_archived, false) or x."archived_at" is null)
  );
end;
$$;
revoke execute on function "app_private"."list_consent_purposes"(uuid, boolean) from public, anon;
grant execute on function "app_private"."list_consent_purposes"(uuid, boolean) to authenticated, service_role;

-- The purposes as a keyset page: the organization's own and the system ones, by key, the newest version first (ADR 1077). filters is { key, legalBasis (each a value or a list), archived, search (key and title), sort (key, createdAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "app_private"."page_consent_purposes"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_consent_purposes.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or page_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('legalBasis') then
      raise exception 'facet is one of legalBasis' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'legalBasis' then (x."legal_basis"::text)::text end) as v
      from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'createdAt') then
    raise exception 'sort is one of key, createdAt' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "app_private"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_consent_purposes"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_consent_purposes"(uuid, jsonb) to authenticated, service_role;

-- One purpose, or a not-found error. Any member of the organization reads its own and the system purposes.
create or replace function "app_private"."get_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."consent_purposes"%rowtype;
begin
  select * into v_row from "app_private"."consent_purposes" x where x."id" = get_consent_purpose.purpose_id;
  if not found then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_consent_purpose"(uuid) from public, anon;
grant execute on function "app_private"."get_consent_purpose"(uuid) to authenticated, service_role;

-- Records a decision on a purpose for record subject_type/subject_id: status
-- granted or refused. A representative names the contact who decided. The
-- decision ends the grant it replaces. evidence is { signatureId,
-- submissionId, attachmentId }; a purpose that requires a signature needs
-- signatureId to grant.
create or replace function "app_private"."record_consent"(
  subject_type text,
  subject_id text,
  purpose_key text,
  status text,
  given_by text default 'self',
  given_by_contact_id uuid default null,
  expires_at timestamptz default null,
  scope jsonb default '{}'::jsonb,
  evidence jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_purpose "app_private"."consent_purposes";
  v_row "app_private"."consents";
  v_given_by text := coalesce(record_consent.given_by, 'self');
  v_contact uuid := record_consent.given_by_contact_id;
  v_scope jsonb := coalesce(record_consent.scope, '{}'::jsonb);
  v_evidence jsonb := coalesce(record_consent.evidence, '{}'::jsonb);
  v_until timestamptz := record_consent.expires_at;
  v_signature uuid;
  v_submission uuid;
  v_attachment uuid;
  v_representative uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_tenant := (null::text)::uuid;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record consent for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))) then
    v_representative := null::uuid;
    if v_representative is not null then
      v_given_by := 'representative';
      v_contact := v_representative;
    else
      v_given_by := 'self';
      v_contact := null;
    end if;
  end if;
  if record_consent.status is null or record_consent.status not in ('granted', 'refused') then
    raise exception 'status is granted or refused; withdraw_consent withdraws a consent' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  -- An agent may refuse or withdraw for the person, never agree for them.
  if record_consent.status = 'granted' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  if v_given_by not in ('self', 'representative') then
    raise exception 'given_by is self or representative' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'self' and v_contact is not null then
    raise exception 'only a representative''s consent names a contact' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'representative' then
    if v_contact is null then
      raise exception 'a representative''s consent names the contact who gave it' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    if not true then
      raise exception 'the contact doesn''t represent this record with authority to act' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
  end if;
  if jsonb_typeof(v_scope) <> 'object' or jsonb_typeof(v_evidence) <> 'object' then
    raise exception 'scope and evidence are JSON objects' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_purpose from "app_private"."consent_purposes" x
  where x."key" = record_consent.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if not found then
    if exists (
      select 1 from "app_private"."consent_purposes" x
      where x."key" = record_consent.purpose_key and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    ) then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_evidence ? 'signatureId' and not pg_input_is_valid(v_evidence ->> 'signatureId', 'uuid') then
    raise exception 'evidence.signatureId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_signature := (v_evidence ->> 'signatureId')::uuid;
  if v_evidence ? 'submissionId' and not pg_input_is_valid(v_evidence ->> 'submissionId', 'uuid') then
    raise exception 'evidence.submissionId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_submission := (v_evidence ->> 'submissionId')::uuid;
  if v_evidence ? 'attachmentId' and not pg_input_is_valid(v_evidence ->> 'attachmentId', 'uuid') then
    raise exception 'evidence.attachmentId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_attachment := (v_evidence ->> 'attachmentId')::uuid;
  if record_consent.status = 'granted' and v_purpose."requires_signature" and v_signature is null then
    raise exception 'this purpose needs a signature to grant consent' using errcode = '22023', hint = 'CONSENT_SIGNATURE_REQUIRED';
  end if;
  if record_consent.status = 'refused' then
    v_until := null;
  elsif v_until is null and v_purpose."valid_months" is not null then
    v_until := now() + make_interval(months => v_purpose."valid_months");
  end if;
  if v_until is not null and v_until <= now() then
    raise exception 'expires_at is in the past' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_record"(uuid, text, text, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid, $5::text)', v_hook::oid::regproc)
        using v_tenant, record_consent.subject_type, record_consent.subject_id, v_purpose."id", record_consent.status;
    end if;
  end;
  update "app_private"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(), "withdrawn_reason" = 'superseded'
  where x."subject_type" = record_consent.subject_type and x."subject_id" = record_consent.subject_id
    and x."tenant_id" = v_tenant and x."status" = 'granted'
    and x."purpose_id" in (
      select y."id" from "app_private"."consent_purposes" y
      where y."key" = v_purpose."key" and (y."tenant_id" = v_tenant or y."tenant_id" is null)
    );
  insert into "app_private"."consents" ("tenant_id", "purpose_id", "subject_type", "subject_id", "given_by", "given_by_contact_id", "grantor_id", "status", "scope", "expires_at", "signature_id", "submission_id", "attachment_id", "created_by")
  values (v_tenant, v_purpose."id", record_consent.subject_type, record_consent.subject_id, v_given_by, v_contact, auth.uid(), record_consent.status, v_scope, v_until, v_signature, v_submission, v_attachment, auth.uid())
  returning * into v_row;
  if record_consent.status = 'granted' then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "app_private"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a granted consent. The service role, members with
-- consents.record who read the record, the record's own guest, a
-- representative with authority to act and whoever recorded it may withdraw.
create or replace function "app_private"."withdraw_consent"(consent_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."consents";
  v_purpose "app_private"."consent_purposes";
  v_reason text := nullif(trim(withdraw_consent.reason), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."consents" x where x."id" = withdraw_consent.consent_id for update;
  if not found then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.record'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false) or coalesce(v_row."grantor_id" = auth.uid(), false)) then
    if (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
      raise exception 'not allowed to withdraw this consent' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if v_row."status" = 'withdrawn' then
    raise exception 'the consent is already withdrawn' using errcode = '22023', hint = 'CONSENT_ALREADY_WITHDRAWN';
  end if;
  if v_row."status" <> 'granted' then
    raise exception 'only a granted consent can be withdrawn' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  update "app_private"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(),
    "withdrawn_reason" = v_reason
  where x."id" = v_row."id"
  returning * into v_row;
  select * into v_purpose from "app_private"."consent_purposes" x where x."id" = v_row."purpose_id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "app_private"."withdraw_consent"(uuid, text) from public, anon;
grant execute on function "app_private"."withdraw_consent"(uuid, text) to authenticated, service_role;

-- Whether record subject_type/subject_id has a consent in force for the
-- current version of purpose_key: granted and not past expires_at. False for
-- a caller who can't read the record's consents.
create or replace function "app_private"."consent_active"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_purpose uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(consent_active.subject_type, consent_active.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return false;
  end if;
  select x."id" into v_purpose from "app_private"."consent_purposes" x
  where x."key" = consent_active.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  return v_purpose is not null and exists (
    select 1 from "app_private"."consents" x
    where x."tenant_id" = v_tenant and x."purpose_id" = v_purpose
      and x."subject_type" = consent_active.subject_type and x."subject_id" = consent_active.subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "app_private"."consent_active"(text, text, text) from public, anon;
grant execute on function "app_private"."consent_active"(text, text, text) to authenticated, service_role;

-- The consents of a record: the latest decision per purpose key, or with
-- include_history every decision, the newest first.
create or replace function "app_private"."list_consents"(subject_type text, subject_id text, include_history boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consents.subject_type, list_consents.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consents of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(l.item order by l.key, l.created desc, l.id), '[]'::jsonb)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'purposeId', x."purpose_id", 'purposeKey', y."key", 'purposeTitle', y."title", 'purposeVersion', y."version", 'legalBasis', y."legal_basis", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'givenBy', x."given_by", 'givenByContactId', x."given_by_contact_id", 'givenByUserId', x."grantor_id", 'status', x."status", 'scope', coalesce(x."scope", '{}'::jsonb), 'grantedAt', x."granted_at", 'validUntil', x."expires_at", 'withdrawnAt', x."withdrawn_at", 'withdrawnReason', x."withdrawn_reason", 'signatureId', x."signature_id", 'submissionId', x."submission_id", 'attachmentId', x."attachment_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'active', (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))) as item, y."key" as key, x."created_at" as created, x."id" as id,
        row_number() over (partition by y."key" order by x."created_at" desc, x."id" desc) as n
      from "app_private"."consents" x
      join "app_private"."consent_purposes" y on y."id" = x."purpose_id"
      where x."tenant_id" = v_tenant
        and x."subject_type" = list_consents.subject_type and x."subject_id" = list_consents.subject_id
    ) l
    where coalesce(list_consents.include_history, false) or l.n = 1
  );
end;
$$;
revoke execute on function "app_private"."list_consents"(text, text, boolean) from public, anon;
grant execute on function "app_private"."list_consents"(text, text, boolean) to authenticated, service_role;

-- Marks every granted consent past expires_at expired and records
-- consent.expired for each. Run it on a schedule; returns how many expired.
create or replace function "app_private"."expire_consents"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."consents";
  v_purpose "app_private"."consent_purposes";
  v_count integer := 0;
begin
  for v_row in
    update "app_private"."consents" x set "status" = 'expired'
    where x."status" = 'granted' and x."expires_at" <= now()
    returning x.*
  loop
    select * into v_purpose from "app_private"."consent_purposes" y where y."id" = v_row."purpose_id";
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."expire_consents"() from public, anon, authenticated;
grant execute on function "app_private"."expire_consents"() to service_role;

-- Parses the core and Disclosed Vendors segments of an IAB TCF v2 TC string.
create or replace function "app_private"."parse_tc_string"(tc_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_core text := split_part(coalesce(tc_string, ''), '.', 1);
  v_bits text := '';
  v_segment text;
  v_vendors varbit;
  v_max integer;
  v_at integer;
  v_first integer;
  v_last integer;
  v_ranges int4multirange;
  i integer;
begin
  if v_core !~ '^[A-Za-z0-9_-]{36,}$' then
    raise exception 'a TC string is base64url text of at least 36 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_core) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_core, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 213 then
    raise exception 'the TC string is shorter than a core segment' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if substring(v_bits from 1 for 6)::bit(6)::bigint <> 2 then
    raise exception 'only TCF v2 TC strings are supported' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- TCF v2.2 is policy version 4; the IAB stopped accepting earlier strings.
  if substring(v_bits from 133 for 6)::bit(6)::bigint < 4 then
    raise exception 'the TC string is older than TCF v2.2 (policy version 4)' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- The other segments follow in any order; the first 3 bits are the type, and
  -- 1 is Disclosed Vendors. TCF v2.3 made that segment mandatory.
  foreach v_segment in array (string_to_array(tc_string, '.'))[2:] loop
    if v_segment !~ '^[A-Za-z0-9_-]+$' then
      raise exception 'a TC string segment is base64url text' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    continue when (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', left(v_segment, 1)) - 1) >> 3 <> 1;
    select string_agg((strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', c) - 1)::bit(6)::text, '' order by n)::varbit into v_vendors
    from string_to_table(v_segment, null) with ordinality as t(c, n);
    if length(v_vendors) < 20 then
      raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_max := substring(v_vendors from 4 for 16)::bit(16)::integer;
    if get_bit(v_vendors, 19) = 0 then
      if length(v_vendors) < 20 + v_max then
        raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
      end if;
      select range_agg(int4range(k, k, '[]')) into v_ranges
      from generate_series(1, v_max) k where get_bit(v_vendors, 19 + k) = 1;
    else
      v_at := 33;
      for i in 1 .. substring(v_vendors from 21 for 12)::bit(12)::integer loop
        if length(v_vendors) < v_at + 16 then
          raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_first := substring(v_vendors from v_at + 1 for 16)::bit(16)::integer;
        v_last := v_first;
        if get_bit(v_vendors, v_at - 1) = 1 then
          if length(v_vendors) < v_at + 32 then
            raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
          end if;
          v_last := substring(v_vendors from v_at + 17 for 16)::bit(16)::integer;
          v_at := v_at + 16;
        end if;
        v_at := v_at + 17;
        if v_first < 1 or v_last < v_first then
          raise exception 'a Disclosed Vendors range starts after it ends' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_ranges := coalesce(v_ranges, '{}') + int4multirange(int4range(v_first, v_last, '[]'));
      end loop;
    end if;
    v_ranges := coalesce(v_ranges, '{}');
  end loop;
  return jsonb_build_object(
    'version', substring(v_bits from 1 for 6)::bit(6)::bigint,
    'created', to_jsonb(to_timestamp(substring(v_bits from 7 for 36)::bit(36)::bigint / 10.0)),
    'lastUpdated', to_jsonb(to_timestamp(substring(v_bits from 43 for 36)::bit(36)::bigint / 10.0)),
    'cmpId', substring(v_bits from 79 for 12)::bit(12)::bigint,
    'cmpVersion', substring(v_bits from 91 for 12)::bit(12)::bigint,
    'consentScreen', substring(v_bits from 103 for 6)::bit(6)::bigint,
    'consentLanguage', chr(65 + (substring(v_bits from 109 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 115 for 6)::bit(6)::int)),
    'vendorListVersion', substring(v_bits from 121 for 12)::bit(12)::bigint,
    'tcfPolicyVersion', substring(v_bits from 133 for 6)::bit(6)::bigint,
    'tcfV22', substring(v_bits from 133 for 6)::bit(6)::bigint >= 4,
    'isServiceSpecific', substring(v_bits from 139 for 1) = '1',
    'useNonStandardTexts', substring(v_bits from 140 for 1) = '1',
    'specialFeatureOptIns', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 12) k where substring(v_bits from 140 + k for 1) = '1'),
    'purposesConsent', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 152 + k for 1) = '1'),
    'purposesLiTransparency', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 176 + k for 1) = '1'),
    'purposeOneTreatment', substring(v_bits from 201 for 1) = '1',
    'publisherCc', chr(65 + (substring(v_bits from 202 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 208 for 6)::bit(6)::int)),
    'disclosedVendors', case when v_ranges is not null then (
      select coalesce(jsonb_agg(jsonb_build_array(lower(r), upper(r) - 1) order by lower(r)), '[]'::jsonb) from unnest(v_ranges) r
    ) end
  );
end;
$$;
revoke execute on function "app_private"."parse_tc_string"(text) from public, anon, authenticated;

-- Reads the header of a GPP string and keeps its sections.
create or replace function "app_private"."parse_gpp_string"(gpp_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_header text := split_part(coalesce(gpp_string, ''), '~', 1);
  v_bits text := '';
  i integer;
  v_sections jsonb;
begin
  if v_header !~ '^[A-Za-z0-9_-]{4,}$' then
    raise exception 'a GPP string starts with a base64url header' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_header) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_header, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 12 or substring(v_bits from 1 for 6)::bit(6)::int <> 3 then
    raise exception 'the GPP header has type 3' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  select coalesce(jsonb_agg(s order by n), '[]'::jsonb) into v_sections
  from unnest(string_to_array(gpp_string, '~')) with ordinality as t(s, n)
  where n > 1;
  return jsonb_build_object(
    'type', substring(v_bits from 1 for 6)::bit(6)::int,
    'version', substring(v_bits from 7 for 6)::bit(6)::int,
    'sections', v_sections
  );
end;
$$;
revoke execute on function "app_private"."parse_gpp_string"(text) from public, anon, authenticated;

-- Records a signal for record subject_type/subject_id as consent evidence.
-- kind gpc: value is the Sec-GPC header value, 1, and purpose_keys names the
-- purposes it opts out of; each gets a refused consent. kind tcf or gpp: value
-- is the string, parsed and kept; consent_id optionally ties it to a consent
-- of the same record. The raw value is kept either way.
create or replace function "app_private"."record_consent_signal"(
  subject_type text,
  subject_id text,
  kind text,
  value text,
  purpose_keys text[] default '{}',
  consent_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_value text := trim(coalesce(record_consent_signal.value, ''));
  v_keys text[] := coalesce(record_consent_signal.purpose_keys, '{}');
  v_parsed jsonb;
  v_key text;
  v_ids uuid[] := '{}';
  v_decision jsonb;
  v_row "app_private"."consent_signals";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent_signal.subject_type, record_consent_signal.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record a consent signal for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if record_consent_signal.kind is null or record_consent_signal.kind not in ('gpc', 'tcf', 'gpp') then
    raise exception 'kind is gpc, tcf or gpp' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if length(v_value) not between 1 and 8192 then
    raise exception 'value is 1 to 8192 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if record_consent_signal.kind = 'gpc' then
    if v_value <> '1' then
      raise exception 'the Sec-GPC header is 1 when the person opts out' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if cardinality(v_keys) = 0 then
      raise exception 'purpose_keys names the purposes the signal opts out of' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if record_consent_signal.consent_id is not null then
      raise exception 'a Sec-GPC signal creates its own consents' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := jsonb_build_object('header', 'Sec-GPC', 'optOut', true, 'purposeKeys', to_jsonb(v_keys));
    foreach v_key in array v_keys loop
      v_decision := "app_private"."record_consent"(record_consent_signal.subject_type, record_consent_signal.subject_id, v_key, 'refused');
      v_ids := v_ids || (v_decision ->> 'id')::uuid;
    end loop;
  else
    if cardinality(v_keys) > 0 then
      raise exception 'purpose_keys applies to a Sec-GPC signal only' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := case record_consent_signal.kind
      when 'tcf' then "app_private"."parse_tc_string"(v_value)
      else "app_private"."parse_gpp_string"(v_value)
    end;
    if record_consent_signal.consent_id is not null then
      if not exists (
        select 1 from "app_private"."consents" x
        where x."id" = record_consent_signal.consent_id and x."tenant_id" = v_tenant
          and x."subject_type" = record_consent_signal.subject_type and x."subject_id" = record_consent_signal.subject_id
      ) then
        raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
      end if;
      v_ids := array[record_consent_signal.consent_id];
    end if;
  end if;
  insert into "app_private"."consent_signals" ("tenant_id", "subject_type", "subject_id", "kind", "raw", "parsed", "consent_ids", "created_by")
  values (v_tenant, record_consent_signal.subject_type, record_consent_signal.subject_id, record_consent_signal.kind, v_value, v_parsed, v_ids, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'kind', v_row."kind", 'raw', v_row."raw", 'parsed', v_row."parsed", 'consentIds', to_jsonb(v_row."consent_ids"), 'receivedAt', v_row."received_at");
end;
$$;
revoke execute on function "app_private"."record_consent_signal"(text, text, text, text, text[], uuid) from public, anon;
grant execute on function "app_private"."record_consent_signal"(text, text, text, text, text[], uuid) to authenticated, service_role;

-- The signals recorded for a record, the newest first.
create or replace function "app_private"."list_consent_signals"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_signals.subject_type, list_consent_signals.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent signals of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'kind', x."kind", 'raw', x."raw", 'parsed', x."parsed", 'consentIds', to_jsonb(x."consent_ids"), 'receivedAt', x."received_at") order by x."received_at" desc, x."id"), '[]'::jsonb)
    from "app_private"."consent_signals" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_signals.subject_type and x."subject_id" = list_consent_signals.subject_id
  );
end;
$$;
revoke execute on function "app_private"."list_consent_signals"(text, text) from public, anon;
grant execute on function "app_private"."list_consent_signals"(text, text) to authenticated, service_role;

-- Issues the receipt for a consent decision: who, what, when, on which
-- purpose version and with which evidence, plus the SHA-256 of its text. The
-- same consent and status give the same receipt back; a withdrawal is a
-- second receipt.
create or replace function "app_private"."issue_consent_receipt"(consent_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."consents";
  v_purpose "app_private"."consent_purposes";
  v_receipt "app_private"."consent_receipts";
  v_id uuid := gen_random_uuid();
  v_issued timestamptz := now();
  v_doc jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."consents" x where x."id" = issue_consent_receipt.consent_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  select * into v_receipt from "app_private"."consent_receipts" x where x."consent_id" = v_row."id" and x."status" = v_row."status";
  if found then
    return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
  end if;
  select * into v_purpose from "app_private"."consent_purposes" x where x."id" = v_row."purpose_id";
  v_doc := jsonb_build_object(
    'format', 'better-supabase/consent-receipt@1',
    'receiptId', v_id,
    'issuedAt', v_issued,
    'organizationId', v_row."tenant_id",
    'subject', jsonb_build_object('type', v_row."subject_type", 'id', v_row."subject_id"),
    'purpose', jsonb_build_object('key', v_purpose."key", 'title', v_purpose."title", 'version', v_purpose."version", 'legalBasis', v_purpose."legal_basis"),
    'consent', jsonb_build_object('id', v_row."id", 'status', v_row."status", 'givenBy', v_row."given_by", 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'scope', coalesce(v_row."scope", '{}'::jsonb)),
    'evidence', jsonb_build_object(
      'signatureId', v_row."signature_id",
      'submissionId', v_row."submission_id",
      'attachmentId', v_row."attachment_id",
      'signals', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'receivedAt', y."received_at") order by y."received_at", y."id"), '[]'::jsonb) from "app_private"."consent_signals" y where v_row."id" = any(y."consent_ids"))
    )
  );
  insert into "app_private"."consent_receipts" ("id", "tenant_id", "subject_type", "subject_id", "consent_id", "status", "receipt", "digest", "issued_at")
  values (v_id, v_row."tenant_id", v_row."subject_type", v_row."subject_id", v_row."id", v_row."status", v_doc, encode(sha256(convert_to(v_doc::text, 'UTF8')), 'hex'), v_issued)
  returning * into v_receipt;
  null;
  return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
end;
$$;
revoke execute on function "app_private"."issue_consent_receipt"(uuid) from public, anon;
grant execute on function "app_private"."issue_consent_receipt"(uuid) to authenticated, service_role;

-- The receipts of a record's consents, the newest first.
create or replace function "app_private"."list_consent_receipts"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_receipts.subject_type, list_consent_receipts.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent receipts of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg((x."receipt" || jsonb_build_object('digest', x."digest")) order by x."issued_at" desc, x."id"), '[]'::jsonb)
    from "app_private"."consent_receipts" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_receipts.subject_type and x."subject_id" = list_consent_receipts.subject_id
  );
end;
$$;
revoke execute on function "app_private"."list_consent_receipts"(text, text) from public, anon;
grant execute on function "app_private"."list_consent_receipts"(text, text) to authenticated, service_role;


-- Whether a send for purpose_key to record subject_type/subject_id of tenant
-- has to wait: the purpose is a current purpose of the organization (or a
-- system purpose) whose lawful basis is consent, and no consent is in force.
-- False for an unknown or archived purpose and for any other lawful basis.
-- Called by the sends of other blocks, so it is not part of the Data API.
create or replace function "app_private"."consent_missing"(tenant uuid, subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_purpose uuid;
  v_basis text;
begin
  if purpose_key is null or tenant is null then
    return false;
  end if;
  select x."id", x."legal_basis"::text into v_purpose, v_basis from "app_private"."consent_purposes" x
  where x."key" = purpose_key
    and (x."tenant_id" = tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if v_purpose is null or v_basis <> 'consent' then
    return false;
  end if;
  return not exists (
    select 1 from "app_private"."consents" x
    where x."tenant_id" = tenant and x."purpose_id" = v_purpose
      and x."subject_type" = subject_type and x."subject_id" = subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "app_private"."consent_missing"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "app_private"."consent_missing"(uuid, text, text, text) to service_role;

-- Whether a send for purpose_key to record subject_type/subject_id has to wait
-- for consent (see consent_missing). True for a caller who can't read the
-- record's consents, so a gate never opens by mistake.
create or replace function "app_private"."requires_consent"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(requires_consent.subject_type, requires_consent.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return true;
  end if;
  return "app_private"."consent_missing"(v_tenant, subject_type, subject_id, purpose_key);
end;
$$;
revoke execute on function "app_private"."requires_consent"(text, text, text) from public, anon;
grant execute on function "app_private"."requires_consent"(text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."consent_purposes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "app_private"."consent_purposes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."consent_purposes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."consent_purposes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."consents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("grantor_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."consents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."consents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."consents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."consent_signals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("created_by" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."consent_signals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."consent_signals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."consent_signals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."consent_receipts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."consent_receipts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."consent_receipts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."consent_receipts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."consent_purposes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block-data consents
-- @bsb-hash sha256:75bbd3251d7271aedc139089507b6011d9694a53e34c5e5b8cc42ccd7a84baf2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('consents', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block consents@3 managed
-- @bsb-hash sha256:6da9131b3bf81f2fbc1e3ece024d0d02cd760c5e74391cbd61736fc927295560
-- Consent per record and purpose: the purposes an organization asks consent for with their lawful basis and version, each decision with who made it (the person or a representative) and its signature, form or file as evidence, withdrawals and expiry. consent_active() answers whether processing may go ahead.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Consent per record and purpose: what an organization asks consent for, each
-- decision with who made it and its evidence, withdrawals and expiry.
create table "better_supabase"."consent_purposes" (
  "id" uuid primary key default gen_random_uuid(),
  -- Null for a system purpose every organization uses.
  "tenant_id" uuid,
  "key" text not null constraint bsb_consent_purposes_key_check check ("key" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "title" text not null constraint bsb_consent_purposes_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_consent_purposes_description_check check ("description" is null or length("description") <= 4000),
  "legal_basis" text not null default 'consent' constraint bsb_consent_purposes_legal_basis_check check ("legal_basis" in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest')),
  "version" text not null default '1' constraint bsb_consent_purposes_version_check check (length("version") >= 1 and length("version") <= 40),
  "requires_signature" boolean not null default false,
  "valid_months" integer constraint bsb_consent_purposes_valid_months_check check ("valid_months" is null or "valid_months" >= 1 and "valid_months" <= 1200),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "consent_purposes_key_idx" on "better_supabase"."consent_purposes" ("tenant_id", "key", "version") nulls not distinct;
alter table "better_supabase"."consent_purposes" enable row level security;
revoke all on "better_supabase"."consent_purposes" from public, anon, authenticated;
grant select on "better_supabase"."consent_purposes" to authenticated;
grant all on "better_supabase"."consent_purposes" to service_role;
create policy bsb_consent_purposes_read on "better_supabase"."consent_purposes"
  for select to authenticated
  using ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())));
create table "better_supabase"."consents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "purpose_id" uuid not null references "better_supabase"."consent_purposes" ("id") on delete restrict,
  "subject_type" text not null,
  "subject_id" text not null,
  "given_by" text not null default 'self' constraint bsb_consents_given_by_check check ("given_by" in ('self', 'representative')),
  -- The contact person who decided for the record, when a representative did.
  "given_by_contact_id" uuid,
  "grantor_id" uuid,
  "status" text not null constraint bsb_consents_status_check check ("status" in ('granted', 'refused', 'withdrawn', 'expired')),
  "scope" jsonb not null default '{}'::jsonb constraint bsb_consents_scope_check check (jsonb_typeof("scope") = 'object'),
  -- When the decision was made, for a refusal too.
  "granted_at" timestamptz not null default now(),
  "expires_at" timestamptz,
  "withdrawn_at" timestamptz,
  "withdrawn_reason" text constraint bsb_consents_withdrawn_reason_check check ("withdrawn_reason" is null or length("withdrawn_reason") <= 1000),
  "signature_id" uuid,
  "submission_id" uuid,
  "attachment_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_consents_check check ("given_by" <> 'representative' or "given_by_contact_id" is not null),
  constraint bsb_consents_check1 check ("status" <> 'withdrawn' or "withdrawn_at" is not null)
);
-- One grant in force per record and purpose version.
create unique index "consents_granted_idx" on "better_supabase"."consents" ("subject_type", "subject_id", "purpose_id") where "status" = 'granted';
create index "consents_subject_idx" on "better_supabase"."consents" ("tenant_id", "subject_type", "subject_id", "created_at" desc);
create index "consents_purpose_idx" on "better_supabase"."consents" ("purpose_id");
create index "consents_expiry_idx" on "better_supabase"."consents" ("expires_at") where "status" = 'granted' and "expires_at" is not null;
alter table "better_supabase"."consents" enable row level security;
revoke all on "better_supabase"."consents" from public, anon, authenticated;
grant select on "better_supabase"."consents" to authenticated;
grant all on "better_supabase"."consents" to service_role;
create policy bsb_consents_read on "better_supabase"."consents"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and coalesce("better_supabase"."can_subject"("better_supabase"."consents"."subject_type", "better_supabase"."consents"."subject_id", 'read'), false)) or "grantor_id" = (select auth.uid()));


-- A signal a browser or consent platform sent for a record: the Sec-GPC header,
-- an IAB TCF v2.2 TC string or a GPP string, with what was parsed from it.
create table "better_supabase"."consent_signals" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "kind" text not null constraint bsb_consent_signals_kind_check check ("kind" in ('gpc', 'tcf', 'gpp')),
  "raw" text not null constraint bsb_consent_signals_raw_check check (length("raw") >= 1 and length("raw") <= 8192),
  "parsed" jsonb not null default '{}'::jsonb constraint bsb_consent_signals_parsed_check check (jsonb_typeof("parsed") = 'object'),
  "consent_ids" uuid[] not null default '{}',
  "created_by" uuid,
  "received_at" timestamptz not null default now()
);
create index "consent_signals_subject_idx" on "better_supabase"."consent_signals" ("tenant_id", "subject_type", "subject_id", "received_at" desc);
alter table "better_supabase"."consent_signals" enable row level security;
revoke all on "better_supabase"."consent_signals" from public, anon, authenticated;
grant select on "better_supabase"."consent_signals" to authenticated;
grant all on "better_supabase"."consent_signals" to service_role;
create policy bsb_consent_signals_read on "better_supabase"."consent_signals"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read')) or "created_by" = (select auth.uid()));

-- A receipt for one consent decision: the document handed to the person, with
-- the SHA-256 of its text. One receipt per consent and status, never changed.
create table "better_supabase"."consent_receipts" (
  "id" uuid primary key,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "consent_id" uuid not null references "better_supabase"."consents" ("id") on delete cascade,
  "status" text not null,
  "receipt" jsonb not null constraint bsb_consent_receipts_receipt_check check (jsonb_typeof("receipt") = 'object'),
  "digest" text not null constraint bsb_consent_receipts_digest_check check ("digest" ~ '^[0-9a-f]{64}$'),
  "issued_at" timestamptz not null default now(),
  unique ("consent_id", "status")
);
create index "consent_receipts_tenant_idx" on "better_supabase"."consent_receipts" ("tenant_id", "issued_at" desc);
alter table "better_supabase"."consent_receipts" enable row level security;
revoke all on "better_supabase"."consent_receipts" from public, anon, authenticated;
grant select on "better_supabase"."consent_receipts" to authenticated;
grant all on "better_supabase"."consent_receipts" to service_role;
create policy bsb_consent_receipts_read on "better_supabase"."consent_receipts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- Creates or changes the purpose with key and version: what the organization
-- asks consent for, its lawful basis, whether it takes a signature and how many
-- months a consent lasts. A null tenant saves a system purpose every
-- organization uses, which takes the service role.
create or replace function "better_supabase"."upsert_consent_purpose"(
  tenant uuid,
  key text,
  title text,
  version text default '1',
  description text default null,
  legal_basis text default 'consent',
  requires_signature boolean default false,
  valid_months integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
  v_key text := lower(trim(upsert_consent_purpose.key));
  v_title text := trim(upsert_consent_purpose.title);
  v_version text := coalesce(nullif(trim(upsert_consent_purpose.version), ''), '1');
  v_description text := nullif(trim(upsert_consent_purpose.description), '');
  v_basis text := coalesce(upsert_consent_purpose.legal_basis, 'consent');
  v_signature boolean := coalesce(upsert_consent_purpose.requires_signature, false);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if upsert_consent_purpose.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'only the service role saves a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_consent_purpose.tenant is not null and coalesce(better_supabase.can('tenant', upsert_consent_purpose.tenant, 'consents.manage'), false))) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a purpose key is lowercase letters, digits, _, - and ., at most 63 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a purpose needs a title of 1 to 200 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_version) > 40 then
    raise exception 'a purpose version is at most 40 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_description) > 4000 then
    raise exception 'a purpose description is at most 4000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_basis not in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest') then
    raise exception 'legal_basis is one of consent, contract, legal_obligation, vital_interest, public_task and legitimate_interest' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if upsert_consent_purpose.valid_months is not null and upsert_consent_purpose.valid_months not between 1 and 1200 then
    raise exception 'valid_months is between 1 and 1200' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x
  where (x."tenant_id" = upsert_consent_purpose.tenant or (x."tenant_id" is null and upsert_consent_purpose.tenant is null))
    and x."key" = v_key and x."version" = v_version
  for update;
  if found then
    if v_row."archived_at" is not null then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    update "better_supabase"."consent_purposes" x set
      "title" = v_title,
    "description" = v_description,
      "legal_basis" = v_basis,
      "requires_signature" = v_signature,
    "updated_at" = now(),
      "valid_months" = upsert_consent_purpose.valid_months
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."consent_purposes" ("tenant_id", "key", "title", "description", "legal_basis", "version", "requires_signature", "valid_months")
    values (upsert_consent_purpose.tenant, v_key, v_title, v_description, v_basis, v_version, v_signature, upsert_consent_purpose.valid_months)
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) from public, anon;
grant execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) to authenticated, service_role;

-- Archives a purpose: no new consent can be recorded for it, and the consents
-- already given stay as they are.
create or replace function "better_supabase"."archive_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = archive_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role archives a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_consent_purpose"(uuid) to authenticated, service_role;

-- Restores an archived purpose: new consents can be recorded for it again.
create or replace function "better_supabase"."restore_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = restore_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role restores a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = null
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_consent_purpose"(uuid) to authenticated, service_role;

-- The purposes an organization asks consent for: its own and the system ones,
-- by key, the newest version first.
create or replace function "better_supabase"."list_consent_purposes"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key", x."created_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_purposes" x
    where (x."tenant_id" = list_consent_purposes.tenant or x."tenant_id" is null)
      and (coalesce(list_consent_purposes.include_archived, false) or x."archived_at" is null)
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) to authenticated, service_role;

-- The purposes as a keyset page: the organization's own and the system ones, by key, the newest version first (ADR 1077). filters is { key, legalBasis (each a value or a list), archived, search (key and title), sort (key, createdAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_consent_purposes"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_consent_purposes.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or page_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('legalBasis') then
      raise exception 'facet is one of legalBasis' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'legalBasis' then (x."legal_basis"::text)::text end) as v
      from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'createdAt') then
    raise exception 'sort is one of key, createdAt' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) to authenticated, service_role;

-- One purpose, or a not-found error. Any member of the organization reads its own and the system purposes.
create or replace function "better_supabase"."get_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes"%rowtype;
begin
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = get_consent_purpose.purpose_id;
  if not found then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."get_consent_purpose"(uuid) to authenticated, service_role;

-- Records a decision on a purpose for record subject_type/subject_id: status
-- granted or refused. A representative names the contact who decided. The
-- decision ends the grant it replaces. evidence is { signatureId,
-- submissionId, attachmentId }; a purpose that requires a signature needs
-- signatureId to grant.
create or replace function "better_supabase"."record_consent"(
  subject_type text,
  subject_id text,
  purpose_key text,
  status text,
  given_by text default 'self',
  given_by_contact_id uuid default null,
  expires_at timestamptz default null,
  scope jsonb default '{}'::jsonb,
  evidence jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_purpose "better_supabase"."consent_purposes";
  v_row "better_supabase"."consents";
  v_given_by text := coalesce(record_consent.given_by, 'self');
  v_contact uuid := record_consent.given_by_contact_id;
  v_scope jsonb := coalesce(record_consent.scope, '{}'::jsonb);
  v_evidence jsonb := coalesce(record_consent.evidence, '{}'::jsonb);
  v_until timestamptz := record_consent.expires_at;
  v_signature uuid;
  v_submission uuid;
  v_attachment uuid;
  v_representative uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_tenant := (null::text)::uuid;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record consent for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))) then
    v_representative := null::uuid;
    if v_representative is not null then
      v_given_by := 'representative';
      v_contact := v_representative;
    else
      v_given_by := 'self';
      v_contact := null;
    end if;
  end if;
  if record_consent.status is null or record_consent.status not in ('granted', 'refused') then
    raise exception 'status is granted or refused; withdraw_consent withdraws a consent' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  -- An agent may refuse or withdraw for the person, never agree for them.
  if record_consent.status = 'granted' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  if v_given_by not in ('self', 'representative') then
    raise exception 'given_by is self or representative' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'self' and v_contact is not null then
    raise exception 'only a representative''s consent names a contact' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'representative' then
    if v_contact is null then
      raise exception 'a representative''s consent names the contact who gave it' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    if not true then
      raise exception 'the contact doesn''t represent this record with authority to act' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
  end if;
  if jsonb_typeof(v_scope) <> 'object' or jsonb_typeof(v_evidence) <> 'object' then
    raise exception 'scope and evidence are JSON objects' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = record_consent.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if not found then
    if exists (
      select 1 from "better_supabase"."consent_purposes" x
      where x."key" = record_consent.purpose_key and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    ) then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_evidence ? 'signatureId' and not pg_input_is_valid(v_evidence ->> 'signatureId', 'uuid') then
    raise exception 'evidence.signatureId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_signature := (v_evidence ->> 'signatureId')::uuid;
  if v_evidence ? 'submissionId' and not pg_input_is_valid(v_evidence ->> 'submissionId', 'uuid') then
    raise exception 'evidence.submissionId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_submission := (v_evidence ->> 'submissionId')::uuid;
  if v_evidence ? 'attachmentId' and not pg_input_is_valid(v_evidence ->> 'attachmentId', 'uuid') then
    raise exception 'evidence.attachmentId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_attachment := (v_evidence ->> 'attachmentId')::uuid;
  if record_consent.status = 'granted' and v_purpose."requires_signature" and v_signature is null then
    raise exception 'this purpose needs a signature to grant consent' using errcode = '22023', hint = 'CONSENT_SIGNATURE_REQUIRED';
  end if;
  if record_consent.status = 'refused' then
    v_until := null;
  elsif v_until is null and v_purpose."valid_months" is not null then
    v_until := now() + make_interval(months => v_purpose."valid_months");
  end if;
  if v_until is not null and v_until <= now() then
    raise exception 'expires_at is in the past' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_record"(uuid, text, text, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid, $5::text)', v_hook::oid::regproc)
        using v_tenant, record_consent.subject_type, record_consent.subject_id, v_purpose."id", record_consent.status;
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(), "withdrawn_reason" = 'superseded'
  where x."subject_type" = record_consent.subject_type and x."subject_id" = record_consent.subject_id
    and x."tenant_id" = v_tenant and x."status" = 'granted'
    and x."purpose_id" in (
      select y."id" from "better_supabase"."consent_purposes" y
      where y."key" = v_purpose."key" and (y."tenant_id" = v_tenant or y."tenant_id" is null)
    );
  insert into "better_supabase"."consents" ("tenant_id", "purpose_id", "subject_type", "subject_id", "given_by", "given_by_contact_id", "grantor_id", "status", "scope", "expires_at", "signature_id", "submission_id", "attachment_id", "created_by")
  values (v_tenant, v_purpose."id", record_consent.subject_type, record_consent.subject_id, v_given_by, v_contact, auth.uid(), record_consent.status, v_scope, v_until, v_signature, v_submission, v_attachment, auth.uid())
  returning * into v_row;
  if record_consent.status = 'granted' then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a granted consent. The service role, members with
-- consents.record who read the record, the record's own guest, a
-- representative with authority to act and whoever recorded it may withdraw.
create or replace function "better_supabase"."withdraw_consent"(consent_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_reason text := nullif(trim(withdraw_consent.reason), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = withdraw_consent.consent_id for update;
  if not found then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.record'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false) or coalesce(v_row."grantor_id" = auth.uid(), false)) then
    if (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
      raise exception 'not allowed to withdraw this consent' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if v_row."status" = 'withdrawn' then
    raise exception 'the consent is already withdrawn' using errcode = '22023', hint = 'CONSENT_ALREADY_WITHDRAWN';
  end if;
  if v_row."status" <> 'granted' then
    raise exception 'only a granted consent can be withdrawn' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(),
    "withdrawn_reason" = v_reason
  where x."id" = v_row."id"
  returning * into v_row;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."withdraw_consent"(uuid, text) from public, anon;
grant execute on function "better_supabase"."withdraw_consent"(uuid, text) to authenticated, service_role;

-- Whether record subject_type/subject_id has a consent in force for the
-- current version of purpose_key: granted and not past expires_at. False for
-- a caller who can't read the record's consents.
create or replace function "better_supabase"."consent_active"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_purpose uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(consent_active.subject_type, consent_active.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return false;
  end if;
  select x."id" into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = consent_active.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  return v_purpose is not null and exists (
    select 1 from "better_supabase"."consents" x
    where x."tenant_id" = v_tenant and x."purpose_id" = v_purpose
      and x."subject_type" = consent_active.subject_type and x."subject_id" = consent_active.subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_active"(text, text, text) from public, anon;
grant execute on function "better_supabase"."consent_active"(text, text, text) to authenticated, service_role;

-- The consents of a record: the latest decision per purpose key, or with
-- include_history every decision, the newest first.
create or replace function "better_supabase"."list_consents"(subject_type text, subject_id text, include_history boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consents.subject_type, list_consents.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consents of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(l.item order by l.key, l.created desc, l.id), '[]'::jsonb)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'purposeId', x."purpose_id", 'purposeKey', y."key", 'purposeTitle', y."title", 'purposeVersion', y."version", 'legalBasis', y."legal_basis", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'givenBy', x."given_by", 'givenByContactId', x."given_by_contact_id", 'givenByUserId', x."grantor_id", 'status', x."status", 'scope', coalesce(x."scope", '{}'::jsonb), 'grantedAt', x."granted_at", 'validUntil', x."expires_at", 'withdrawnAt', x."withdrawn_at", 'withdrawnReason', x."withdrawn_reason", 'signatureId', x."signature_id", 'submissionId', x."submission_id", 'attachmentId', x."attachment_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'active', (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))) as item, y."key" as key, x."created_at" as created, x."id" as id,
        row_number() over (partition by y."key" order by x."created_at" desc, x."id" desc) as n
      from "better_supabase"."consents" x
      join "better_supabase"."consent_purposes" y on y."id" = x."purpose_id"
      where x."tenant_id" = v_tenant
        and x."subject_type" = list_consents.subject_type and x."subject_id" = list_consents.subject_id
    ) l
    where coalesce(list_consents.include_history, false) or l.n = 1
  );
end;
$$;
revoke execute on function "better_supabase"."list_consents"(text, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_consents"(text, text, boolean) to authenticated, service_role;

-- Marks every granted consent past expires_at expired and records
-- consent.expired for each. Run it on a schedule; returns how many expired.
create or replace function "better_supabase"."expire_consents"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_count integer := 0;
begin
  for v_row in
    update "better_supabase"."consents" x set "status" = 'expired'
    where x."status" = 'granted' and x."expires_at" <= now()
    returning x.*
  loop
    select * into v_purpose from "better_supabase"."consent_purposes" y where y."id" = v_row."purpose_id";
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_consents"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_consents"() to service_role;

-- Parses the core and Disclosed Vendors segments of an IAB TCF v2 TC string.
create or replace function "better_supabase"."parse_tc_string"(tc_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_core text := split_part(coalesce(tc_string, ''), '.', 1);
  v_bits text := '';
  v_segment text;
  v_vendors varbit;
  v_max integer;
  v_at integer;
  v_first integer;
  v_last integer;
  v_ranges int4multirange;
  i integer;
begin
  if v_core !~ '^[A-Za-z0-9_-]{36,}$' then
    raise exception 'a TC string is base64url text of at least 36 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_core) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_core, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 213 then
    raise exception 'the TC string is shorter than a core segment' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if substring(v_bits from 1 for 6)::bit(6)::bigint <> 2 then
    raise exception 'only TCF v2 TC strings are supported' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- TCF v2.2 is policy version 4; the IAB stopped accepting earlier strings.
  if substring(v_bits from 133 for 6)::bit(6)::bigint < 4 then
    raise exception 'the TC string is older than TCF v2.2 (policy version 4)' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- The other segments follow in any order; the first 3 bits are the type, and
  -- 1 is Disclosed Vendors. TCF v2.3 made that segment mandatory.
  foreach v_segment in array (string_to_array(tc_string, '.'))[2:] loop
    if v_segment !~ '^[A-Za-z0-9_-]+$' then
      raise exception 'a TC string segment is base64url text' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    continue when (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', left(v_segment, 1)) - 1) >> 3 <> 1;
    select string_agg((strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', c) - 1)::bit(6)::text, '' order by n)::varbit into v_vendors
    from string_to_table(v_segment, null) with ordinality as t(c, n);
    if length(v_vendors) < 20 then
      raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_max := substring(v_vendors from 4 for 16)::bit(16)::integer;
    if get_bit(v_vendors, 19) = 0 then
      if length(v_vendors) < 20 + v_max then
        raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
      end if;
      select range_agg(int4range(k, k, '[]')) into v_ranges
      from generate_series(1, v_max) k where get_bit(v_vendors, 19 + k) = 1;
    else
      v_at := 33;
      for i in 1 .. substring(v_vendors from 21 for 12)::bit(12)::integer loop
        if length(v_vendors) < v_at + 16 then
          raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_first := substring(v_vendors from v_at + 1 for 16)::bit(16)::integer;
        v_last := v_first;
        if get_bit(v_vendors, v_at - 1) = 1 then
          if length(v_vendors) < v_at + 32 then
            raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
          end if;
          v_last := substring(v_vendors from v_at + 17 for 16)::bit(16)::integer;
          v_at := v_at + 16;
        end if;
        v_at := v_at + 17;
        if v_first < 1 or v_last < v_first then
          raise exception 'a Disclosed Vendors range starts after it ends' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_ranges := coalesce(v_ranges, '{}') + int4multirange(int4range(v_first, v_last, '[]'));
      end loop;
    end if;
    v_ranges := coalesce(v_ranges, '{}');
  end loop;
  return jsonb_build_object(
    'version', substring(v_bits from 1 for 6)::bit(6)::bigint,
    'created', to_jsonb(to_timestamp(substring(v_bits from 7 for 36)::bit(36)::bigint / 10.0)),
    'lastUpdated', to_jsonb(to_timestamp(substring(v_bits from 43 for 36)::bit(36)::bigint / 10.0)),
    'cmpId', substring(v_bits from 79 for 12)::bit(12)::bigint,
    'cmpVersion', substring(v_bits from 91 for 12)::bit(12)::bigint,
    'consentScreen', substring(v_bits from 103 for 6)::bit(6)::bigint,
    'consentLanguage', chr(65 + (substring(v_bits from 109 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 115 for 6)::bit(6)::int)),
    'vendorListVersion', substring(v_bits from 121 for 12)::bit(12)::bigint,
    'tcfPolicyVersion', substring(v_bits from 133 for 6)::bit(6)::bigint,
    'tcfV22', substring(v_bits from 133 for 6)::bit(6)::bigint >= 4,
    'isServiceSpecific', substring(v_bits from 139 for 1) = '1',
    'useNonStandardTexts', substring(v_bits from 140 for 1) = '1',
    'specialFeatureOptIns', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 12) k where substring(v_bits from 140 + k for 1) = '1'),
    'purposesConsent', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 152 + k for 1) = '1'),
    'purposesLiTransparency', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 176 + k for 1) = '1'),
    'purposeOneTreatment', substring(v_bits from 201 for 1) = '1',
    'publisherCc', chr(65 + (substring(v_bits from 202 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 208 for 6)::bit(6)::int)),
    'disclosedVendors', case when v_ranges is not null then (
      select coalesce(jsonb_agg(jsonb_build_array(lower(r), upper(r) - 1) order by lower(r)), '[]'::jsonb) from unnest(v_ranges) r
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."parse_tc_string"(text) from public, anon, authenticated;

-- Reads the header of a GPP string and keeps its sections.
create or replace function "better_supabase"."parse_gpp_string"(gpp_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_header text := split_part(coalesce(gpp_string, ''), '~', 1);
  v_bits text := '';
  i integer;
  v_sections jsonb;
begin
  if v_header !~ '^[A-Za-z0-9_-]{4,}$' then
    raise exception 'a GPP string starts with a base64url header' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_header) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_header, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 12 or substring(v_bits from 1 for 6)::bit(6)::int <> 3 then
    raise exception 'the GPP header has type 3' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  select coalesce(jsonb_agg(s order by n), '[]'::jsonb) into v_sections
  from unnest(string_to_array(gpp_string, '~')) with ordinality as t(s, n)
  where n > 1;
  return jsonb_build_object(
    'type', substring(v_bits from 1 for 6)::bit(6)::int,
    'version', substring(v_bits from 7 for 6)::bit(6)::int,
    'sections', v_sections
  );
end;
$$;
revoke execute on function "better_supabase"."parse_gpp_string"(text) from public, anon, authenticated;

-- Records a signal for record subject_type/subject_id as consent evidence.
-- kind gpc: value is the Sec-GPC header value, 1, and purpose_keys names the
-- purposes it opts out of; each gets a refused consent. kind tcf or gpp: value
-- is the string, parsed and kept; consent_id optionally ties it to a consent
-- of the same record. The raw value is kept either way.
create or replace function "better_supabase"."record_consent_signal"(
  subject_type text,
  subject_id text,
  kind text,
  value text,
  purpose_keys text[] default '{}',
  consent_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_value text := trim(coalesce(record_consent_signal.value, ''));
  v_keys text[] := coalesce(record_consent_signal.purpose_keys, '{}');
  v_parsed jsonb;
  v_key text;
  v_ids uuid[] := '{}';
  v_decision jsonb;
  v_row "better_supabase"."consent_signals";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent_signal.subject_type, record_consent_signal.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record a consent signal for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if record_consent_signal.kind is null or record_consent_signal.kind not in ('gpc', 'tcf', 'gpp') then
    raise exception 'kind is gpc, tcf or gpp' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if length(v_value) not between 1 and 8192 then
    raise exception 'value is 1 to 8192 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if record_consent_signal.kind = 'gpc' then
    if v_value <> '1' then
      raise exception 'the Sec-GPC header is 1 when the person opts out' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if cardinality(v_keys) = 0 then
      raise exception 'purpose_keys names the purposes the signal opts out of' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if record_consent_signal.consent_id is not null then
      raise exception 'a Sec-GPC signal creates its own consents' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := jsonb_build_object('header', 'Sec-GPC', 'optOut', true, 'purposeKeys', to_jsonb(v_keys));
    foreach v_key in array v_keys loop
      v_decision := "better_supabase"."record_consent"(record_consent_signal.subject_type, record_consent_signal.subject_id, v_key, 'refused');
      v_ids := v_ids || (v_decision ->> 'id')::uuid;
    end loop;
  else
    if cardinality(v_keys) > 0 then
      raise exception 'purpose_keys applies to a Sec-GPC signal only' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := case record_consent_signal.kind
      when 'tcf' then "better_supabase"."parse_tc_string"(v_value)
      else "better_supabase"."parse_gpp_string"(v_value)
    end;
    if record_consent_signal.consent_id is not null then
      if not exists (
        select 1 from "better_supabase"."consents" x
        where x."id" = record_consent_signal.consent_id and x."tenant_id" = v_tenant
          and x."subject_type" = record_consent_signal.subject_type and x."subject_id" = record_consent_signal.subject_id
      ) then
        raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
      end if;
      v_ids := array[record_consent_signal.consent_id];
    end if;
  end if;
  insert into "better_supabase"."consent_signals" ("tenant_id", "subject_type", "subject_id", "kind", "raw", "parsed", "consent_ids", "created_by")
  values (v_tenant, record_consent_signal.subject_type, record_consent_signal.subject_id, record_consent_signal.kind, v_value, v_parsed, v_ids, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'kind', v_row."kind", 'raw', v_row."raw", 'parsed', v_row."parsed", 'consentIds', to_jsonb(v_row."consent_ids"), 'receivedAt', v_row."received_at");
end;
$$;
revoke execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) from public, anon;
grant execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) to authenticated, service_role;

-- The signals recorded for a record, the newest first.
create or replace function "better_supabase"."list_consent_signals"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_signals.subject_type, list_consent_signals.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent signals of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'kind', x."kind", 'raw', x."raw", 'parsed', x."parsed", 'consentIds', to_jsonb(x."consent_ids"), 'receivedAt', x."received_at") order by x."received_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_signals" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_signals.subject_type and x."subject_id" = list_consent_signals.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_signals"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_signals"(text, text) to authenticated, service_role;

-- Issues the receipt for a consent decision: who, what, when, on which
-- purpose version and with which evidence, plus the SHA-256 of its text. The
-- same consent and status give the same receipt back; a withdrawal is a
-- second receipt.
create or replace function "better_supabase"."issue_consent_receipt"(consent_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_receipt "better_supabase"."consent_receipts";
  v_id uuid := gen_random_uuid();
  v_issued timestamptz := now();
  v_doc jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = issue_consent_receipt.consent_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  select * into v_receipt from "better_supabase"."consent_receipts" x where x."consent_id" = v_row."id" and x."status" = v_row."status";
  if found then
    return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  v_doc := jsonb_build_object(
    'format', 'better-supabase/consent-receipt@1',
    'receiptId', v_id,
    'issuedAt', v_issued,
    'organizationId', v_row."tenant_id",
    'subject', jsonb_build_object('type', v_row."subject_type", 'id', v_row."subject_id"),
    'purpose', jsonb_build_object('key', v_purpose."key", 'title', v_purpose."title", 'version', v_purpose."version", 'legalBasis', v_purpose."legal_basis"),
    'consent', jsonb_build_object('id', v_row."id", 'status', v_row."status", 'givenBy', v_row."given_by", 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'scope', coalesce(v_row."scope", '{}'::jsonb)),
    'evidence', jsonb_build_object(
      'signatureId', v_row."signature_id",
      'submissionId', v_row."submission_id",
      'attachmentId', v_row."attachment_id",
      'signals', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'receivedAt', y."received_at") order by y."received_at", y."id"), '[]'::jsonb) from "better_supabase"."consent_signals" y where v_row."id" = any(y."consent_ids"))
    )
  );
  insert into "better_supabase"."consent_receipts" ("id", "tenant_id", "subject_type", "subject_id", "consent_id", "status", "receipt", "digest", "issued_at")
  values (v_id, v_row."tenant_id", v_row."subject_type", v_row."subject_id", v_row."id", v_row."status", v_doc, encode(sha256(convert_to(v_doc::text, 'UTF8')), 'hex'), v_issued)
  returning * into v_receipt;
  null;
  return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
end;
$$;
revoke execute on function "better_supabase"."issue_consent_receipt"(uuid) from public, anon;
grant execute on function "better_supabase"."issue_consent_receipt"(uuid) to authenticated, service_role;

-- The receipts of a record's consents, the newest first.
create or replace function "better_supabase"."list_consent_receipts"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_receipts.subject_type, list_consent_receipts.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent receipts of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg((x."receipt" || jsonb_build_object('digest', x."digest")) order by x."issued_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_receipts" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_receipts.subject_type and x."subject_id" = list_consent_receipts.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_receipts"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_receipts"(text, text) to authenticated, service_role;


-- Whether a send for purpose_key to record subject_type/subject_id of tenant
-- has to wait: the purpose is a current purpose of the organization (or a
-- system purpose) whose lawful basis is consent, and no consent is in force.
-- False for an unknown or archived purpose and for any other lawful basis.
-- Called by the sends of other blocks, so it is not part of the Data API.
create or replace function "better_supabase"."consent_missing"(tenant uuid, subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_purpose uuid;
  v_basis text;
begin
  if purpose_key is null or tenant is null then
    return false;
  end if;
  select x."id", x."legal_basis"::text into v_purpose, v_basis from "better_supabase"."consent_purposes" x
  where x."key" = purpose_key
    and (x."tenant_id" = tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if v_purpose is null or v_basis <> 'consent' then
    return false;
  end if;
  return not exists (
    select 1 from "better_supabase"."consents" x
    where x."tenant_id" = tenant and x."purpose_id" = v_purpose
      and x."subject_type" = subject_type and x."subject_id" = subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_missing"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."consent_missing"(uuid, text, text, text) to service_role;

-- Whether a send for purpose_key to record subject_type/subject_id has to wait
-- for consent (see consent_missing). True for a caller who can't read the
-- record's consents, so a gate never opens by mistake.
create or replace function "better_supabase"."requires_consent"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(requires_consent.subject_type, requires_consent.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return true;
  end if;
  return "better_supabase"."consent_missing"(v_tenant, subject_type, subject_id, purpose_key);
end;
$$;
revoke execute on function "better_supabase"."requires_consent"(text, text, text) from public, anon;
grant execute on function "better_supabase"."requires_consent"(text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."consent_purposes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_purposes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_purposes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_purposes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("grantor_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_signals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("created_by" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_signals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_signals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_signals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_receipts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_receipts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_receipts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_receipts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."consent_purposes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.consents.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."upsert_consent_purpose"(tenant uuid, key text, title text, version text default '1', description text default null, legal_basis text default 'consent', requires_signature boolean default false, valid_months integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_consent_purpose"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) from public, anon;
grant execute on function "api"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) to authenticated, service_role;

create or replace function "api"."archive_consent_purpose"(purpose_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_consent_purpose"($1) $$;
revoke execute on function "api"."archive_consent_purpose"(uuid) from public, anon;
grant execute on function "api"."archive_consent_purpose"(uuid) to authenticated, service_role;

create or replace function "api"."restore_consent_purpose"(purpose_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_consent_purpose"($1) $$;
revoke execute on function "api"."restore_consent_purpose"(uuid) from public, anon;
grant execute on function "api"."restore_consent_purpose"(uuid) to authenticated, service_role;

create or replace function "api"."list_consent_purposes"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_consent_purposes"($1, $2) $$;
revoke execute on function "api"."list_consent_purposes"(uuid, boolean) from public, anon;
grant execute on function "api"."list_consent_purposes"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."page_consent_purposes"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_consent_purposes"($1, $2) $$;
revoke execute on function "api"."page_consent_purposes"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_consent_purposes"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_consent_purpose"(purpose_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_consent_purpose"($1) $$;
revoke execute on function "api"."get_consent_purpose"(uuid) from public, anon;
grant execute on function "api"."get_consent_purpose"(uuid) to authenticated, service_role;

create or replace function "api"."record_consent"(subject_type text, subject_id text, purpose_key text, status text, given_by text default 'self', given_by_contact_id uuid default null, expires_at timestamptz default null, scope jsonb default '{}'::jsonb, evidence jsonb default '{}'::jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_consent"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) from public, anon;
grant execute on function "api"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."withdraw_consent"(consent_id uuid, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."withdraw_consent"($1, $2) $$;
revoke execute on function "api"."withdraw_consent"(uuid, text) from public, anon;
grant execute on function "api"."withdraw_consent"(uuid, text) to authenticated, service_role;

create or replace function "api"."consent_active"(subject_type text, subject_id text, purpose_key text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."consent_active"($1, $2, $3) $$;
revoke execute on function "api"."consent_active"(text, text, text) from public, anon;
grant execute on function "api"."consent_active"(text, text, text) to authenticated, service_role;

create or replace function "api"."list_consents"(subject_type text, subject_id text, include_history boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_consents"($1, $2, $3) $$;
revoke execute on function "api"."list_consents"(text, text, boolean) from public, anon;
grant execute on function "api"."list_consents"(text, text, boolean) to authenticated, service_role;

create or replace function "api"."expire_consents"()
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."expire_consents"() $$;
revoke execute on function "api"."expire_consents"() from public, anon, authenticated;
grant execute on function "api"."expire_consents"() to service_role;

create or replace function "api"."record_consent_signal"(subject_type text, subject_id text, kind text, value text, purpose_keys text[] default '{}', consent_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_consent_signal"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."record_consent_signal"(text, text, text, text, text[], uuid) from public, anon;
grant execute on function "api"."record_consent_signal"(text, text, text, text, text[], uuid) to authenticated, service_role;

create or replace function "api"."list_consent_signals"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_consent_signals"($1, $2) $$;
revoke execute on function "api"."list_consent_signals"(text, text) from public, anon;
grant execute on function "api"."list_consent_signals"(text, text) to authenticated, service_role;

create or replace function "api"."issue_consent_receipt"(consent_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."issue_consent_receipt"($1) $$;
revoke execute on function "api"."issue_consent_receipt"(uuid) from public, anon;
grant execute on function "api"."issue_consent_receipt"(uuid) to authenticated, service_role;

create or replace function "api"."list_consent_receipts"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_consent_receipts"($1, $2) $$;
revoke execute on function "api"."list_consent_receipts"(text, text) from public, anon;
grant execute on function "api"."list_consent_receipts"(text, text) to authenticated, service_role;

create or replace function "api"."requires_consent"(subject_type text, subject_id text, purpose_key text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."requires_consent"($1, $2, $3) $$;
revoke execute on function "api"."requires_consent"(text, text, text) from public, anon;
grant execute on function "api"."requires_consent"(text, text, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block-data consents
-- @bsb-hash sha256:75bbd3251d7271aedc139089507b6011d9694a53e34c5e5b8cc42ccd7a84baf2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('consents', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block consents@3 managed
-- @bsb-hash sha256:000311ad1b463c2a662d1ecafff556ac7cf836c48bd8b078b3710a7f48b9ba55
-- Consent per record and purpose: the purposes an organization asks consent for with their lawful basis and version, each decision with who made it (the person or a representative) and its signature, form or file as evidence, withdrawals and expiry. consent_active() answers whether processing may go ahead.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Consent per record and purpose: what an organization asks consent for, each
-- decision with who made it and its evidence, withdrawals and expiry.
-- better_supabase.consent_purposes is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."consent_purposes" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."consent_purposes" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."consent_purposes" add column if not exists "key" text constraint bsb_consent_purposes_key_check check ("key" ~ '^[a-z][a-z0-9_.-]{0,62}$');
alter table "better_supabase"."consent_purposes" add column if not exists "title" text constraint bsb_consent_purposes_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."consent_purposes" add column if not exists "description" text constraint bsb_consent_purposes_description_check check ("description" is null or length("description") <= 4000);
alter table "better_supabase"."consent_purposes" add column if not exists "legal_basis" text not null default 'consent' constraint bsb_consent_purposes_legal_basis_check check ("legal_basis" in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest'));
alter table "better_supabase"."consent_purposes" add column if not exists "version" text not null default '1' constraint bsb_consent_purposes_version_check check (length("version") >= 1 and length("version") <= 40);
alter table "better_supabase"."consent_purposes" add column if not exists "requires_signature" boolean not null default false;
alter table "better_supabase"."consent_purposes" add column if not exists "valid_months" integer constraint bsb_consent_purposes_valid_months_check check ("valid_months" is null or "valid_months" >= 1 and "valid_months" <= 1200);
alter table "better_supabase"."consent_purposes" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."consent_purposes" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."consent_purposes" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "consent_purposes_id_idx" on "better_supabase"."consent_purposes" ("id");
create unique index if not exists "consent_purposes_key_idx" on "better_supabase"."consent_purposes" ("tenant_id", "key", "version") nulls not distinct;
alter table "better_supabase"."consent_purposes" enable row level security;
grant select on "better_supabase"."consent_purposes" to authenticated;
grant all on "better_supabase"."consent_purposes" to service_role;
create policy bsb_consent_purposes_select on "better_supabase"."consent_purposes"
  for select to authenticated
  using ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())));
-- better_supabase.consents is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."consents" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."consents" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."consents" add column if not exists "purpose_id" uuid references "better_supabase"."consent_purposes" ("id") on delete restrict;
alter table "better_supabase"."consents" add column if not exists "subject_type" text;
alter table "better_supabase"."consents" add column if not exists "subject_id" text;
alter table "better_supabase"."consents" add column if not exists "given_by" text not null default 'self' constraint bsb_consents_given_by_check check ("given_by" in ('self', 'representative'));
alter table "better_supabase"."consents" add column if not exists "given_by_contact_id" uuid;
alter table "better_supabase"."consents" add column if not exists "grantor_id" uuid;
alter table "better_supabase"."consents" add column if not exists "status" text constraint bsb_consents_status_check check ("status" in ('granted', 'refused', 'withdrawn', 'expired'));
alter table "better_supabase"."consents" add column if not exists "scope" jsonb not null default '{}'::jsonb constraint bsb_consents_scope_check check (jsonb_typeof("scope") = 'object');
alter table "better_supabase"."consents" add column if not exists "granted_at" timestamptz not null default now();
alter table "better_supabase"."consents" add column if not exists "expires_at" timestamptz;
alter table "better_supabase"."consents" add column if not exists "withdrawn_at" timestamptz;
alter table "better_supabase"."consents" add column if not exists "withdrawn_reason" text constraint bsb_consents_withdrawn_reason_check check ("withdrawn_reason" is null or length("withdrawn_reason") <= 1000);
alter table "better_supabase"."consents" add column if not exists "signature_id" uuid;
alter table "better_supabase"."consents" add column if not exists "submission_id" uuid;
alter table "better_supabase"."consents" add column if not exists "attachment_id" uuid;
alter table "better_supabase"."consents" add column if not exists "created_by" uuid;
alter table "better_supabase"."consents" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "consents_id_idx" on "better_supabase"."consents" ("id");
-- One grant in force per record and purpose version.
create unique index if not exists "consents_granted_idx" on "better_supabase"."consents" ("subject_type", "subject_id", "purpose_id") where "status" = 'granted';
create index if not exists "consents_subject_idx" on "better_supabase"."consents" ("tenant_id", "subject_type", "subject_id", "created_at" desc);
create index if not exists "consents_purpose_idx" on "better_supabase"."consents" ("purpose_id");
create index if not exists "consents_expiry_idx" on "better_supabase"."consents" ("expires_at") where "status" = 'granted' and "expires_at" is not null;
alter table "better_supabase"."consents" enable row level security;
grant select on "better_supabase"."consents" to authenticated;
grant all on "better_supabase"."consents" to service_role;
create policy bsb_consents_select on "better_supabase"."consents"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and coalesce("better_supabase"."can_subject"("better_supabase"."consents"."subject_type", "better_supabase"."consents"."subject_id", 'read'), false)) or "grantor_id" = (select auth.uid()));


-- A signal a browser or consent platform sent for a record: the Sec-GPC header,
-- an IAB TCF v2.2 TC string or a GPP string, with what was parsed from it.
-- better_supabase.consent_signals is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."consent_signals" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."consent_signals" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."consent_signals" add column if not exists "subject_type" text;
alter table "better_supabase"."consent_signals" add column if not exists "subject_id" text;
alter table "better_supabase"."consent_signals" add column if not exists "kind" text constraint bsb_consent_signals_kind_check check ("kind" in ('gpc', 'tcf', 'gpp'));
alter table "better_supabase"."consent_signals" add column if not exists "raw" text constraint bsb_consent_signals_raw_check check (length("raw") >= 1 and length("raw") <= 8192);
alter table "better_supabase"."consent_signals" add column if not exists "parsed" jsonb not null default '{}'::jsonb constraint bsb_consent_signals_parsed_check check (jsonb_typeof("parsed") = 'object');
alter table "better_supabase"."consent_signals" add column if not exists "consent_ids" uuid[] not null default '{}';
alter table "better_supabase"."consent_signals" add column if not exists "created_by" uuid;
alter table "better_supabase"."consent_signals" add column if not exists "received_at" timestamptz not null default now();
create index if not exists "consent_signals_id_idx" on "better_supabase"."consent_signals" ("id");
create index if not exists "consent_signals_subject_idx" on "better_supabase"."consent_signals" ("tenant_id", "subject_type", "subject_id", "received_at" desc);
alter table "better_supabase"."consent_signals" enable row level security;
grant select on "better_supabase"."consent_signals" to authenticated;
grant all on "better_supabase"."consent_signals" to service_role;
create policy bsb_consent_signals_select on "better_supabase"."consent_signals"
  for select to authenticated
  using (("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read')) or "created_by" = (select auth.uid()));

-- A receipt for one consent decision: the document handed to the person, with
-- the SHA-256 of its text. One receipt per consent and status, never changed.
-- better_supabase.consent_receipts is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."consent_receipts" add column if not exists "id" uuid;
alter table "better_supabase"."consent_receipts" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."consent_receipts" add column if not exists "subject_type" text;
alter table "better_supabase"."consent_receipts" add column if not exists "subject_id" text;
alter table "better_supabase"."consent_receipts" add column if not exists "consent_id" uuid references "better_supabase"."consents" ("id") on delete cascade;
alter table "better_supabase"."consent_receipts" add column if not exists "status" text;
alter table "better_supabase"."consent_receipts" add column if not exists "receipt" jsonb constraint bsb_consent_receipts_receipt_check check (jsonb_typeof("receipt") = 'object');
alter table "better_supabase"."consent_receipts" add column if not exists "digest" text constraint bsb_consent_receipts_digest_check check ("digest" ~ '^[0-9a-f]{64}$');
alter table "better_supabase"."consent_receipts" add column if not exists "issued_at" timestamptz not null default now();
create index if not exists "consent_receipts_id_idx" on "better_supabase"."consent_receipts" ("id");
create index if not exists "consent_receipts_consent_id_idx" on "better_supabase"."consent_receipts" ("consent_id");
create index if not exists "consent_receipts_tenant_idx" on "better_supabase"."consent_receipts" ("tenant_id", "issued_at" desc);
alter table "better_supabase"."consent_receipts" enable row level security;
grant select on "better_supabase"."consent_receipts" to authenticated;
grant all on "better_supabase"."consent_receipts" to service_role;
create policy bsb_consent_receipts_select on "better_supabase"."consent_receipts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- Creates or changes the purpose with key and version: what the organization
-- asks consent for, its lawful basis, whether it takes a signature and how many
-- months a consent lasts. A null tenant saves a system purpose every
-- organization uses, which takes the service role.
create or replace function "better_supabase"."upsert_consent_purpose"(
  tenant uuid,
  key text,
  title text,
  version text default '1',
  description text default null,
  legal_basis text default 'consent',
  requires_signature boolean default false,
  valid_months integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
  v_key text := lower(trim(upsert_consent_purpose.key));
  v_title text := trim(upsert_consent_purpose.title);
  v_version text := coalesce(nullif(trim(upsert_consent_purpose.version), ''), '1');
  v_description text := nullif(trim(upsert_consent_purpose.description), '');
  v_basis text := coalesce(upsert_consent_purpose.legal_basis, 'consent');
  v_signature boolean := coalesce(upsert_consent_purpose.requires_signature, false);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if upsert_consent_purpose.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'only the service role saves a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_consent_purpose.tenant is not null and coalesce(better_supabase.can('tenant', upsert_consent_purpose.tenant, 'consents.manage'), false))) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a purpose key is lowercase letters, digits, _, - and ., at most 63 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a purpose needs a title of 1 to 200 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_version) > 40 then
    raise exception 'a purpose version is at most 40 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_description) > 4000 then
    raise exception 'a purpose description is at most 4000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_basis not in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest') then
    raise exception 'legal_basis is one of consent, contract, legal_obligation, vital_interest, public_task and legitimate_interest' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if upsert_consent_purpose.valid_months is not null and upsert_consent_purpose.valid_months not between 1 and 1200 then
    raise exception 'valid_months is between 1 and 1200' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x
  where (x."tenant_id" = upsert_consent_purpose.tenant or (x."tenant_id" is null and upsert_consent_purpose.tenant is null))
    and x."key" = v_key and x."version" = v_version
  for update;
  if found then
    if v_row."archived_at" is not null then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    update "better_supabase"."consent_purposes" x set
      "title" = v_title,
    "description" = v_description,
      "legal_basis" = better_supabase.as_column_type(v_basis, (null::"better_supabase"."consent_purposes")."legal_basis"),
      "requires_signature" = v_signature,
    "updated_at" = now(),
      "valid_months" = upsert_consent_purpose.valid_months
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."consent_purposes" ("tenant_id", "key", "title", "description", "legal_basis", "version", "requires_signature", "valid_months")
    values (upsert_consent_purpose.tenant, v_key, v_title, v_description, better_supabase.as_column_type(v_basis, (null::"better_supabase"."consent_purposes")."legal_basis"), v_version, v_signature, upsert_consent_purpose.valid_months)
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) from public, anon;
grant execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) to authenticated, service_role;

-- Archives a purpose: no new consent can be recorded for it, and the consents
-- already given stay as they are.
create or replace function "better_supabase"."archive_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = archive_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role archives a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_consent_purpose"(uuid) to authenticated, service_role;

-- Restores an archived purpose: new consents can be recorded for it again.
create or replace function "better_supabase"."restore_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = restore_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role restores a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = null
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_consent_purpose"(uuid) to authenticated, service_role;

-- The purposes an organization asks consent for: its own and the system ones,
-- by key, the newest version first.
create or replace function "better_supabase"."list_consent_purposes"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key", x."created_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_purposes" x
    where (x."tenant_id" = list_consent_purposes.tenant or x."tenant_id" is null)
      and (coalesce(list_consent_purposes.include_archived, false) or x."archived_at" is null)
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) to authenticated, service_role;

-- The purposes as a keyset page: the organization's own and the system ones, by key, the newest version first (ADR 1077). filters is { key, legalBasis (each a value or a list), archived, search (key and title), sort (key, createdAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_consent_purposes"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_consent_purposes.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or page_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('legalBasis') then
      raise exception 'facet is one of legalBasis' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'legalBasis' then (x."legal_basis"::text)::text end) as v
      from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'createdAt') then
    raise exception 'sort is one of key, createdAt' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."tenant_id" = page_consent_purposes.tenant or x."tenant_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) to authenticated, service_role;

-- One purpose, or a not-found error. Any member of the organization reads its own and the system purposes.
create or replace function "better_supabase"."get_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes"%rowtype;
begin
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = get_consent_purpose.purpose_id;
  if not found then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."tenant_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."get_consent_purpose"(uuid) to authenticated, service_role;

-- Records a decision on a purpose for record subject_type/subject_id: status
-- granted or refused. A representative names the contact who decided. The
-- decision ends the grant it replaces. evidence is { signatureId,
-- submissionId, attachmentId }; a purpose that requires a signature needs
-- signatureId to grant.
create or replace function "better_supabase"."record_consent"(
  subject_type text,
  subject_id text,
  purpose_key text,
  status text,
  given_by text default 'self',
  given_by_contact_id uuid default null,
  expires_at timestamptz default null,
  scope jsonb default '{}'::jsonb,
  evidence jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_purpose "better_supabase"."consent_purposes";
  v_row "better_supabase"."consents";
  v_given_by text := coalesce(record_consent.given_by, 'self');
  v_contact uuid := record_consent.given_by_contact_id;
  v_scope jsonb := coalesce(record_consent.scope, '{}'::jsonb);
  v_evidence jsonb := coalesce(record_consent.evidence, '{}'::jsonb);
  v_until timestamptz := record_consent.expires_at;
  v_signature uuid;
  v_submission uuid;
  v_attachment uuid;
  v_representative uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_tenant := (null::text)::uuid;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record consent for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))) then
    v_representative := null::uuid;
    if v_representative is not null then
      v_given_by := 'representative';
      v_contact := v_representative;
    else
      v_given_by := 'self';
      v_contact := null;
    end if;
  end if;
  if record_consent.status is null or record_consent.status not in ('granted', 'refused') then
    raise exception 'status is granted or refused; withdraw_consent withdraws a consent' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  -- An agent may refuse or withdraw for the person, never agree for them.
  if record_consent.status = 'granted' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  if v_given_by not in ('self', 'representative') then
    raise exception 'given_by is self or representative' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'self' and v_contact is not null then
    raise exception 'only a representative''s consent names a contact' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'representative' then
    if v_contact is null then
      raise exception 'a representative''s consent names the contact who gave it' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    if not true then
      raise exception 'the contact doesn''t represent this record with authority to act' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
  end if;
  if jsonb_typeof(v_scope) <> 'object' or jsonb_typeof(v_evidence) <> 'object' then
    raise exception 'scope and evidence are JSON objects' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = record_consent.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if not found then
    if exists (
      select 1 from "better_supabase"."consent_purposes" x
      where x."key" = record_consent.purpose_key and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    ) then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_evidence ? 'signatureId' and not pg_input_is_valid(v_evidence ->> 'signatureId', 'uuid') then
    raise exception 'evidence.signatureId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_signature := (v_evidence ->> 'signatureId')::uuid;
  if v_evidence ? 'submissionId' and not pg_input_is_valid(v_evidence ->> 'submissionId', 'uuid') then
    raise exception 'evidence.submissionId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_submission := (v_evidence ->> 'submissionId')::uuid;
  if v_evidence ? 'attachmentId' and not pg_input_is_valid(v_evidence ->> 'attachmentId', 'uuid') then
    raise exception 'evidence.attachmentId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_attachment := (v_evidence ->> 'attachmentId')::uuid;
  if record_consent.status = 'granted' and v_purpose."requires_signature" and v_signature is null then
    raise exception 'this purpose needs a signature to grant consent' using errcode = '22023', hint = 'CONSENT_SIGNATURE_REQUIRED';
  end if;
  if record_consent.status = 'refused' then
    v_until := null;
  elsif v_until is null and v_purpose."valid_months" is not null then
    v_until := now() + make_interval(months => v_purpose."valid_months");
  end if;
  if v_until is not null and v_until <= now() then
    raise exception 'expires_at is in the past' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_record"(uuid, text, text, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid, $5::text)', v_hook::oid::regproc)
        using v_tenant, record_consent.subject_type, record_consent.subject_id, v_purpose."id", record_consent.status;
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = better_supabase.as_column_type('withdrawn', (null::"better_supabase"."consents")."status"),
    "withdrawn_at" = now(), "withdrawn_reason" = 'superseded'
  where x."subject_type" = record_consent.subject_type and x."subject_id" = record_consent.subject_id
    and x."tenant_id" = v_tenant and x."status" = 'granted'
    and x."purpose_id" in (
      select y."id" from "better_supabase"."consent_purposes" y
      where y."key" = v_purpose."key" and (y."tenant_id" = v_tenant or y."tenant_id" is null)
    );
  insert into "better_supabase"."consents" ("tenant_id", "purpose_id", "subject_type", "subject_id", "given_by", "given_by_contact_id", "grantor_id", "status", "scope", "expires_at", "signature_id", "submission_id", "attachment_id", "created_by")
  values (v_tenant, v_purpose."id", record_consent.subject_type, record_consent.subject_id, better_supabase.as_column_type(v_given_by, (null::"better_supabase"."consents")."given_by"), v_contact, auth.uid(), better_supabase.as_column_type(record_consent.status, (null::"better_supabase"."consents")."status"), v_scope, v_until, v_signature, v_submission, v_attachment, auth.uid())
  returning * into v_row;
  if record_consent.status = 'granted' then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a granted consent. The service role, members with
-- consents.record who read the record, the record's own guest, a
-- representative with authority to act and whoever recorded it may withdraw.
create or replace function "better_supabase"."withdraw_consent"(consent_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_reason text := nullif(trim(withdraw_consent.reason), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = withdraw_consent.consent_id for update;
  if not found then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.record'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false) or coalesce(v_row."grantor_id" = auth.uid(), false)) then
    if (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
      raise exception 'not allowed to withdraw this consent' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if v_row."status" = 'withdrawn' then
    raise exception 'the consent is already withdrawn' using errcode = '22023', hint = 'CONSENT_ALREADY_WITHDRAWN';
  end if;
  if v_row."status" <> 'granted' then
    raise exception 'only a granted consent can be withdrawn' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = better_supabase.as_column_type('withdrawn', (null::"better_supabase"."consents")."status"),
    "withdrawn_at" = now(),
    "withdrawn_reason" = v_reason
  where x."id" = v_row."id"
  returning * into v_row;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."withdraw_consent"(uuid, text) from public, anon;
grant execute on function "better_supabase"."withdraw_consent"(uuid, text) to authenticated, service_role;

-- Whether record subject_type/subject_id has a consent in force for the
-- current version of purpose_key: granted and not past expires_at. False for
-- a caller who can't read the record's consents.
create or replace function "better_supabase"."consent_active"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_purpose uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(consent_active.subject_type, consent_active.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return false;
  end if;
  select x."id" into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = consent_active.purpose_key
    and (x."tenant_id" = v_tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  return v_purpose is not null and exists (
    select 1 from "better_supabase"."consents" x
    where x."tenant_id" = v_tenant and x."purpose_id" = v_purpose
      and x."subject_type" = consent_active.subject_type and x."subject_id" = consent_active.subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_active"(text, text, text) from public, anon;
grant execute on function "better_supabase"."consent_active"(text, text, text) to authenticated, service_role;

-- The consents of a record: the latest decision per purpose key, or with
-- include_history every decision, the newest first.
create or replace function "better_supabase"."list_consents"(subject_type text, subject_id text, include_history boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consents.subject_type, list_consents.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consents of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(l.item order by l.key, l.created desc, l.id), '[]'::jsonb)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'purposeId', x."purpose_id", 'purposeKey', y."key", 'purposeTitle', y."title", 'purposeVersion', y."version", 'legalBasis', y."legal_basis", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'givenBy', x."given_by", 'givenByContactId', x."given_by_contact_id", 'givenByUserId', x."grantor_id", 'status', x."status", 'scope', coalesce(x."scope", '{}'::jsonb), 'grantedAt', x."granted_at", 'validUntil', x."expires_at", 'withdrawnAt', x."withdrawn_at", 'withdrawnReason', x."withdrawn_reason", 'signatureId', x."signature_id", 'submissionId', x."submission_id", 'attachmentId', x."attachment_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'active', (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))) as item, y."key" as key, x."created_at" as created, x."id" as id,
        row_number() over (partition by y."key" order by x."created_at" desc, x."id" desc) as n
      from "better_supabase"."consents" x
      join "better_supabase"."consent_purposes" y on y."id" = x."purpose_id"
      where x."tenant_id" = v_tenant
        and x."subject_type" = list_consents.subject_type and x."subject_id" = list_consents.subject_id
    ) l
    where coalesce(list_consents.include_history, false) or l.n = 1
  );
end;
$$;
revoke execute on function "better_supabase"."list_consents"(text, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_consents"(text, text, boolean) to authenticated, service_role;

-- Marks every granted consent past expires_at expired and records
-- consent.expired for each. Run it on a schedule; returns how many expired.
create or replace function "better_supabase"."expire_consents"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_count integer := 0;
begin
  for v_row in
    update "better_supabase"."consents" x set "status" = better_supabase.as_column_type('expired', (null::"better_supabase"."consents")."status")
    where x."status" = 'granted' and x."expires_at" <= now()
    returning x.*
  loop
    select * into v_purpose from "better_supabase"."consent_purposes" y where y."id" = v_row."purpose_id";
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_consents"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_consents"() to service_role;

-- Parses the core and Disclosed Vendors segments of an IAB TCF v2 TC string.
create or replace function "better_supabase"."parse_tc_string"(tc_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_core text := split_part(coalesce(tc_string, ''), '.', 1);
  v_bits text := '';
  v_segment text;
  v_vendors varbit;
  v_max integer;
  v_at integer;
  v_first integer;
  v_last integer;
  v_ranges int4multirange;
  i integer;
begin
  if v_core !~ '^[A-Za-z0-9_-]{36,}$' then
    raise exception 'a TC string is base64url text of at least 36 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_core) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_core, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 213 then
    raise exception 'the TC string is shorter than a core segment' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if substring(v_bits from 1 for 6)::bit(6)::bigint <> 2 then
    raise exception 'only TCF v2 TC strings are supported' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- TCF v2.2 is policy version 4; the IAB stopped accepting earlier strings.
  if substring(v_bits from 133 for 6)::bit(6)::bigint < 4 then
    raise exception 'the TC string is older than TCF v2.2 (policy version 4)' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- The other segments follow in any order; the first 3 bits are the type, and
  -- 1 is Disclosed Vendors. TCF v2.3 made that segment mandatory.
  foreach v_segment in array (string_to_array(tc_string, '.'))[2:] loop
    if v_segment !~ '^[A-Za-z0-9_-]+$' then
      raise exception 'a TC string segment is base64url text' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    continue when (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', left(v_segment, 1)) - 1) >> 3 <> 1;
    select string_agg((strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', c) - 1)::bit(6)::text, '' order by n)::varbit into v_vendors
    from string_to_table(v_segment, null) with ordinality as t(c, n);
    if length(v_vendors) < 20 then
      raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_max := substring(v_vendors from 4 for 16)::bit(16)::integer;
    if get_bit(v_vendors, 19) = 0 then
      if length(v_vendors) < 20 + v_max then
        raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
      end if;
      select range_agg(int4range(k, k, '[]')) into v_ranges
      from generate_series(1, v_max) k where get_bit(v_vendors, 19 + k) = 1;
    else
      v_at := 33;
      for i in 1 .. substring(v_vendors from 21 for 12)::bit(12)::integer loop
        if length(v_vendors) < v_at + 16 then
          raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_first := substring(v_vendors from v_at + 1 for 16)::bit(16)::integer;
        v_last := v_first;
        if get_bit(v_vendors, v_at - 1) = 1 then
          if length(v_vendors) < v_at + 32 then
            raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
          end if;
          v_last := substring(v_vendors from v_at + 17 for 16)::bit(16)::integer;
          v_at := v_at + 16;
        end if;
        v_at := v_at + 17;
        if v_first < 1 or v_last < v_first then
          raise exception 'a Disclosed Vendors range starts after it ends' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_ranges := coalesce(v_ranges, '{}') + int4multirange(int4range(v_first, v_last, '[]'));
      end loop;
    end if;
    v_ranges := coalesce(v_ranges, '{}');
  end loop;
  return jsonb_build_object(
    'version', substring(v_bits from 1 for 6)::bit(6)::bigint,
    'created', to_jsonb(to_timestamp(substring(v_bits from 7 for 36)::bit(36)::bigint / 10.0)),
    'lastUpdated', to_jsonb(to_timestamp(substring(v_bits from 43 for 36)::bit(36)::bigint / 10.0)),
    'cmpId', substring(v_bits from 79 for 12)::bit(12)::bigint,
    'cmpVersion', substring(v_bits from 91 for 12)::bit(12)::bigint,
    'consentScreen', substring(v_bits from 103 for 6)::bit(6)::bigint,
    'consentLanguage', chr(65 + (substring(v_bits from 109 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 115 for 6)::bit(6)::int)),
    'vendorListVersion', substring(v_bits from 121 for 12)::bit(12)::bigint,
    'tcfPolicyVersion', substring(v_bits from 133 for 6)::bit(6)::bigint,
    'tcfV22', substring(v_bits from 133 for 6)::bit(6)::bigint >= 4,
    'isServiceSpecific', substring(v_bits from 139 for 1) = '1',
    'useNonStandardTexts', substring(v_bits from 140 for 1) = '1',
    'specialFeatureOptIns', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 12) k where substring(v_bits from 140 + k for 1) = '1'),
    'purposesConsent', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 152 + k for 1) = '1'),
    'purposesLiTransparency', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 176 + k for 1) = '1'),
    'purposeOneTreatment', substring(v_bits from 201 for 1) = '1',
    'publisherCc', chr(65 + (substring(v_bits from 202 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 208 for 6)::bit(6)::int)),
    'disclosedVendors', case when v_ranges is not null then (
      select coalesce(jsonb_agg(jsonb_build_array(lower(r), upper(r) - 1) order by lower(r)), '[]'::jsonb) from unnest(v_ranges) r
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."parse_tc_string"(text) from public, anon, authenticated;

-- Reads the header of a GPP string and keeps its sections.
create or replace function "better_supabase"."parse_gpp_string"(gpp_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_header text := split_part(coalesce(gpp_string, ''), '~', 1);
  v_bits text := '';
  i integer;
  v_sections jsonb;
begin
  if v_header !~ '^[A-Za-z0-9_-]{4,}$' then
    raise exception 'a GPP string starts with a base64url header' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_header) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_header, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 12 or substring(v_bits from 1 for 6)::bit(6)::int <> 3 then
    raise exception 'the GPP header has type 3' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  select coalesce(jsonb_agg(s order by n), '[]'::jsonb) into v_sections
  from unnest(string_to_array(gpp_string, '~')) with ordinality as t(s, n)
  where n > 1;
  return jsonb_build_object(
    'type', substring(v_bits from 1 for 6)::bit(6)::int,
    'version', substring(v_bits from 7 for 6)::bit(6)::int,
    'sections', v_sections
  );
end;
$$;
revoke execute on function "better_supabase"."parse_gpp_string"(text) from public, anon, authenticated;

-- Records a signal for record subject_type/subject_id as consent evidence.
-- kind gpc: value is the Sec-GPC header value, 1, and purpose_keys names the
-- purposes it opts out of; each gets a refused consent. kind tcf or gpp: value
-- is the string, parsed and kept; consent_id optionally ties it to a consent
-- of the same record. The raw value is kept either way.
create or replace function "better_supabase"."record_consent_signal"(
  subject_type text,
  subject_id text,
  kind text,
  value text,
  purpose_keys text[] default '{}',
  consent_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_value text := trim(coalesce(record_consent_signal.value, ''));
  v_keys text[] := coalesce(record_consent_signal.purpose_keys, '{}');
  v_parsed jsonb;
  v_key text;
  v_ids uuid[] := '{}';
  v_decision jsonb;
  v_row "better_supabase"."consent_signals";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent_signal.subject_type, record_consent_signal.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record a consent signal for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if record_consent_signal.kind is null or record_consent_signal.kind not in ('gpc', 'tcf', 'gpp') then
    raise exception 'kind is gpc, tcf or gpp' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if length(v_value) not between 1 and 8192 then
    raise exception 'value is 1 to 8192 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if record_consent_signal.kind = 'gpc' then
    if v_value <> '1' then
      raise exception 'the Sec-GPC header is 1 when the person opts out' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if cardinality(v_keys) = 0 then
      raise exception 'purpose_keys names the purposes the signal opts out of' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if record_consent_signal.consent_id is not null then
      raise exception 'a Sec-GPC signal creates its own consents' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := jsonb_build_object('header', 'Sec-GPC', 'optOut', true, 'purposeKeys', to_jsonb(v_keys));
    foreach v_key in array v_keys loop
      v_decision := "better_supabase"."record_consent"(record_consent_signal.subject_type, record_consent_signal.subject_id, v_key, 'refused');
      v_ids := v_ids || (v_decision ->> 'id')::uuid;
    end loop;
  else
    if cardinality(v_keys) > 0 then
      raise exception 'purpose_keys applies to a Sec-GPC signal only' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := case record_consent_signal.kind
      when 'tcf' then "better_supabase"."parse_tc_string"(v_value)
      else "better_supabase"."parse_gpp_string"(v_value)
    end;
    if record_consent_signal.consent_id is not null then
      if not exists (
        select 1 from "better_supabase"."consents" x
        where x."id" = record_consent_signal.consent_id and x."tenant_id" = v_tenant
          and x."subject_type" = record_consent_signal.subject_type and x."subject_id" = record_consent_signal.subject_id
      ) then
        raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
      end if;
      v_ids := array[record_consent_signal.consent_id];
    end if;
  end if;
  insert into "better_supabase"."consent_signals" ("tenant_id", "subject_type", "subject_id", "kind", "raw", "parsed", "consent_ids", "created_by")
  values (v_tenant, record_consent_signal.subject_type, record_consent_signal.subject_id, record_consent_signal.kind, v_value, v_parsed, v_ids, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'kind', v_row."kind", 'raw', v_row."raw", 'parsed', v_row."parsed", 'consentIds', to_jsonb(v_row."consent_ids"), 'receivedAt', v_row."received_at");
end;
$$;
revoke execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) from public, anon;
grant execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) to authenticated, service_role;

-- The signals recorded for a record, the newest first.
create or replace function "better_supabase"."list_consent_signals"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_signals.subject_type, list_consent_signals.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent signals of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'kind', x."kind", 'raw', x."raw", 'parsed', x."parsed", 'consentIds', to_jsonb(x."consent_ids"), 'receivedAt', x."received_at") order by x."received_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_signals" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_signals.subject_type and x."subject_id" = list_consent_signals.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_signals"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_signals"(text, text) to authenticated, service_role;

-- Issues the receipt for a consent decision: who, what, when, on which
-- purpose version and with which evidence, plus the SHA-256 of its text. The
-- same consent and status give the same receipt back; a withdrawal is a
-- second receipt.
create or replace function "better_supabase"."issue_consent_receipt"(consent_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_receipt "better_supabase"."consent_receipts";
  v_id uuid := gen_random_uuid();
  v_issued timestamptz := now();
  v_doc jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = issue_consent_receipt.consent_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  select * into v_receipt from "better_supabase"."consent_receipts" x where x."consent_id" = v_row."id" and x."status" = v_row."status";
  if found then
    return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  v_doc := jsonb_build_object(
    'format', 'better-supabase/consent-receipt@1',
    'receiptId', v_id,
    'issuedAt', v_issued,
    'organizationId', v_row."tenant_id",
    'subject', jsonb_build_object('type', v_row."subject_type", 'id', v_row."subject_id"),
    'purpose', jsonb_build_object('key', v_purpose."key", 'title', v_purpose."title", 'version', v_purpose."version", 'legalBasis', v_purpose."legal_basis"),
    'consent', jsonb_build_object('id', v_row."id", 'status', v_row."status", 'givenBy', v_row."given_by", 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'scope', coalesce(v_row."scope", '{}'::jsonb)),
    'evidence', jsonb_build_object(
      'signatureId', v_row."signature_id",
      'submissionId', v_row."submission_id",
      'attachmentId', v_row."attachment_id",
      'signals', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'receivedAt', y."received_at") order by y."received_at", y."id"), '[]'::jsonb) from "better_supabase"."consent_signals" y where v_row."id" = any(y."consent_ids"))
    )
  );
  insert into "better_supabase"."consent_receipts" ("id", "tenant_id", "subject_type", "subject_id", "consent_id", "status", "receipt", "digest", "issued_at")
  values (v_id, v_row."tenant_id", v_row."subject_type", v_row."subject_id", v_row."id", v_row."status", v_doc, encode(sha256(convert_to(v_doc::text, 'UTF8')), 'hex'), v_issued)
  returning * into v_receipt;
  null;
  return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
end;
$$;
revoke execute on function "better_supabase"."issue_consent_receipt"(uuid) from public, anon;
grant execute on function "better_supabase"."issue_consent_receipt"(uuid) to authenticated, service_role;

-- The receipts of a record's consents, the newest first.
create or replace function "better_supabase"."list_consent_receipts"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_receipts.subject_type, list_consent_receipts.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent receipts of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg((x."receipt" || jsonb_build_object('digest', x."digest")) order by x."issued_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_receipts" x
    where x."tenant_id" = v_tenant
      and x."subject_type" = list_consent_receipts.subject_type and x."subject_id" = list_consent_receipts.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_receipts"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_receipts"(text, text) to authenticated, service_role;


-- Whether a send for purpose_key to record subject_type/subject_id of tenant
-- has to wait: the purpose is a current purpose of the organization (or a
-- system purpose) whose lawful basis is consent, and no consent is in force.
-- False for an unknown or archived purpose and for any other lawful basis.
-- Called by the sends of other blocks, so it is not part of the Data API.
create or replace function "better_supabase"."consent_missing"(tenant uuid, subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_purpose uuid;
  v_basis text;
begin
  if purpose_key is null or tenant is null then
    return false;
  end if;
  select x."id", x."legal_basis"::text into v_purpose, v_basis from "better_supabase"."consent_purposes" x
  where x."key" = purpose_key
    and (x."tenant_id" = tenant or x."tenant_id" is null)
    and x."archived_at" is null
  order by (x."tenant_id" is null), x."created_at" desc, x."id"
  limit 1;
  if v_purpose is null or v_basis <> 'consent' then
    return false;
  end if;
  return not exists (
    select 1 from "better_supabase"."consents" x
    where x."tenant_id" = tenant and x."purpose_id" = v_purpose
      and x."subject_type" = subject_type and x."subject_id" = subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_missing"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."consent_missing"(uuid, text, text, text) to service_role;

-- Whether a send for purpose_key to record subject_type/subject_id has to wait
-- for consent (see consent_missing). True for a caller who can't read the
-- record's consents, so a gate never opens by mistake.
create or replace function "better_supabase"."requires_consent"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(requires_consent.subject_type, requires_consent.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return true;
  end if;
  return "better_supabase"."consent_missing"(v_tenant, subject_type, subject_id, purpose_key);
end;
$$;
revoke execute on function "better_supabase"."requires_consent"(text, text, text) from public, anon;
grant execute on function "better_supabase"."requires_consent"(text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."consent_purposes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_purposes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_purposes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_purposes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("grantor_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_signals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("created_by" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_signals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_signals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_signals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_receipts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_receipts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_receipts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_receipts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."consent_purposes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block-data consents
-- @bsb-hash sha256:75bbd3251d7271aedc139089507b6011d9694a53e34c5e5b8cc42ccd7a84baf2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('consents', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block consents@3 managed
-- @bsb-hash sha256:4d2707b4c2d9e9c50c026b059eb783cb6e36e588eb337688b7f0a970aa3c1700
-- Consent per record and purpose: the purposes an organization asks consent for with their lawful basis and version, each decision with who made it (the person or a representative) and its signature, form or file as evidence, withdrawals and expiry. consent_active() answers whether processing may go ahead.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Consent per record and purpose: what an organization asks consent for, each
-- decision with who made it and its evidence, withdrawals and expiry.
create table "better_supabase"."consent_purposes" (
  "id" uuid primary key default gen_random_uuid(),
  -- Null for a system purpose every organization uses.
  "org_id" uuid,
  "key" text not null constraint bsb_consent_purposes_key_check check ("key" ~ '^[a-z][a-z0-9_.-]{0,62}$'),
  "title" text not null constraint bsb_consent_purposes_title_check check (length("title") >= 1 and length("title") <= 200),
  "description" text constraint bsb_consent_purposes_description_check check ("description" is null or length("description") <= 4000),
  "legal_basis" text not null default 'consent' constraint bsb_consent_purposes_legal_basis_check check ("legal_basis" in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest')),
  "version" text not null default '1' constraint bsb_consent_purposes_version_check check (length("version") >= 1 and length("version") <= 40),
  "requires_signature" boolean not null default false,
  "valid_months" integer constraint bsb_consent_purposes_valid_months_check check ("valid_months" is null or "valid_months" >= 1 and "valid_months" <= 1200),
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "consent_purposes_key_idx" on "better_supabase"."consent_purposes" ("org_id", "key", "version") nulls not distinct;
alter table "better_supabase"."consent_purposes" enable row level security;
revoke all on "better_supabase"."consent_purposes" from public, anon, authenticated;
grant select on "better_supabase"."consent_purposes" to authenticated;
grant all on "better_supabase"."consent_purposes" to service_role;
create policy bsb_consent_purposes_read on "better_supabase"."consent_purposes"
  for select to authenticated
  using ("org_id" is null or "org_id" = any(array(select better_supabase.member_organization_ids())));
create table "better_supabase"."consents" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "purpose_id" uuid not null references "better_supabase"."consent_purposes" ("id") on delete restrict,
  "subject_type" text not null,
  "subject_id" text not null,
  "given_by" text not null default 'self' constraint bsb_consents_given_by_check check ("given_by" in ('self', 'representative')),
  -- The contact person who decided for the record, when a representative did.
  "given_by_contact_id" uuid,
  "grantor_id" uuid,
  "status" text not null constraint bsb_consents_status_check check ("status" in ('granted', 'refused', 'withdrawn', 'expired')),
  "scope" jsonb not null default '{}'::jsonb constraint bsb_consents_scope_check check (jsonb_typeof("scope") = 'object'),
  -- When the decision was made, for a refusal too.
  "granted_at" timestamptz not null default now(),
  "expires_at" timestamptz,
  "withdrawn_at" timestamptz,
  "withdrawn_reason" text constraint bsb_consents_withdrawn_reason_check check ("withdrawn_reason" is null or length("withdrawn_reason") <= 1000),
  "signature_id" uuid,
  "submission_id" uuid,
  "attachment_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_consents_check check ("given_by" <> 'representative' or "given_by_contact_id" is not null),
  constraint bsb_consents_check1 check ("status" <> 'withdrawn' or "withdrawn_at" is not null)
);
-- One grant in force per record and purpose version.
create unique index "consents_granted_idx" on "better_supabase"."consents" ("subject_type", "subject_id", "purpose_id") where "status" = 'granted';
create index "consents_subject_idx" on "better_supabase"."consents" ("org_id", "subject_type", "subject_id", "created_at" desc);
create index "consents_purpose_idx" on "better_supabase"."consents" ("purpose_id");
create index "consents_expiry_idx" on "better_supabase"."consents" ("expires_at") where "status" = 'granted' and "expires_at" is not null;
alter table "better_supabase"."consents" enable row level security;
revoke all on "better_supabase"."consents" from public, anon, authenticated;
grant select on "better_supabase"."consents" to authenticated;
grant all on "better_supabase"."consents" to service_role;
create policy bsb_consents_read on "better_supabase"."consents"
  for select to authenticated
  using (("org_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and coalesce("better_supabase"."can_subject"("better_supabase"."consents"."subject_type", "better_supabase"."consents"."subject_id", 'read'), false)) or "grantor_id" = (select auth.uid()));


-- A signal a browser or consent platform sent for a record: the Sec-GPC header,
-- an IAB TCF v2.2 TC string or a GPP string, with what was parsed from it.
create table "better_supabase"."consent_signals" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "kind" text not null constraint bsb_consent_signals_kind_check check ("kind" in ('gpc', 'tcf', 'gpp')),
  "raw" text not null constraint bsb_consent_signals_raw_check check (length("raw") >= 1 and length("raw") <= 8192),
  "parsed" jsonb not null default '{}'::jsonb constraint bsb_consent_signals_parsed_check check (jsonb_typeof("parsed") = 'object'),
  "consent_ids" uuid[] not null default '{}',
  "created_by" uuid,
  "received_at" timestamptz not null default now()
);
create index "consent_signals_subject_idx" on "better_supabase"."consent_signals" ("org_id", "subject_type", "subject_id", "received_at" desc);
alter table "better_supabase"."consent_signals" enable row level security;
revoke all on "better_supabase"."consent_signals" from public, anon, authenticated;
grant select on "better_supabase"."consent_signals" to authenticated;
grant all on "better_supabase"."consent_signals" to service_role;
create policy bsb_consent_signals_read on "better_supabase"."consent_signals"
  for select to authenticated
  using (("org_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read')) or "created_by" = (select auth.uid()));

-- A receipt for one consent decision: the document handed to the person, with
-- the SHA-256 of its text. One receipt per consent and status, never changed.
create table "better_supabase"."consent_receipts" (
  "id" uuid primary key,
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "consent_id" uuid not null references "better_supabase"."consents" ("id") on delete cascade,
  "status" text not null,
  "receipt" jsonb not null constraint bsb_consent_receipts_receipt_check check (jsonb_typeof("receipt") = 'object'),
  "digest" text not null constraint bsb_consent_receipts_digest_check check ("digest" ~ '^[0-9a-f]{64}$'),
  "issued_at" timestamptz not null default now(),
  unique ("consent_id", "status")
);
create index "consent_receipts_tenant_idx" on "better_supabase"."consent_receipts" ("org_id", "issued_at" desc);
alter table "better_supabase"."consent_receipts" enable row level security;
revoke all on "better_supabase"."consent_receipts" from public, anon, authenticated;
grant select on "better_supabase"."consent_receipts" to authenticated;
grant all on "better_supabase"."consent_receipts" to service_role;
create policy bsb_consent_receipts_read on "better_supabase"."consent_receipts"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))) and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- Creates or changes the purpose with key and version: what the organization
-- asks consent for, its lawful basis, whether it takes a signature and how many
-- months a consent lasts. A null tenant saves a system purpose every
-- organization uses, which takes the service role.
create or replace function "better_supabase"."upsert_consent_purpose"(
  tenant uuid,
  key text,
  title text,
  version text default '1',
  description text default null,
  legal_basis text default 'consent',
  requires_signature boolean default false,
  valid_months integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
  v_key text := lower(trim(upsert_consent_purpose.key));
  v_title text := trim(upsert_consent_purpose.title);
  v_version text := coalesce(nullif(trim(upsert_consent_purpose.version), ''), '1');
  v_description text := nullif(trim(upsert_consent_purpose.description), '');
  v_basis text := coalesce(upsert_consent_purpose.legal_basis, 'consent');
  v_signature boolean := coalesce(upsert_consent_purpose.requires_signature, false);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if upsert_consent_purpose.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'only the service role saves a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_consent_purpose.tenant is not null and coalesce(better_supabase.can('tenant', upsert_consent_purpose.tenant, 'consents.manage'), false))) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_key is null or v_key !~ '^[a-z][a-z0-9_.-]{0,62}$' then
    raise exception 'a purpose key is lowercase letters, digits, _, - and ., at most 63 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 200 then
    raise exception 'a purpose needs a title of 1 to 200 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_version) > 40 then
    raise exception 'a purpose version is at most 40 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_description) > 4000 then
    raise exception 'a purpose description is at most 4000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_basis not in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest') then
    raise exception 'legal_basis is one of consent, contract, legal_obligation, vital_interest, public_task and legitimate_interest' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if upsert_consent_purpose.valid_months is not null and upsert_consent_purpose.valid_months not between 1 and 1200 then
    raise exception 'valid_months is between 1 and 1200' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x
  where (x."org_id" = upsert_consent_purpose.tenant or (x."org_id" is null and upsert_consent_purpose.tenant is null))
    and x."key" = v_key and x."version" = v_version
  for update;
  if found then
    if v_row."archived_at" is not null then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    update "better_supabase"."consent_purposes" x set
      "title" = v_title,
    "description" = v_description,
      "legal_basis" = v_basis,
      "requires_signature" = v_signature,
    "updated_at" = now(),
      "valid_months" = upsert_consent_purpose.valid_months
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    insert into "better_supabase"."consent_purposes" ("org_id", "key", "title", "description", "legal_basis", "version", "requires_signature", "valid_months")
    values (upsert_consent_purpose.tenant, v_key, v_title, v_description, v_basis, v_version, v_signature, upsert_consent_purpose.valid_months)
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) from public, anon;
grant execute on function "better_supabase"."upsert_consent_purpose"(uuid, text, text, text, text, text, boolean, integer) to authenticated, service_role;

-- Archives a purpose: no new consent can be recorded for it, and the consents
-- already given stay as they are.
create or replace function "better_supabase"."archive_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = archive_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."org_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."org_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role archives a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."archive_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_consent_purpose"(uuid) to authenticated, service_role;

-- Restores an archived purpose: new consents can be recorded for it again.
create or replace function "better_supabase"."restore_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = restore_consent_purpose.purpose_id for update;
  if not found then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."org_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."org_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'consents.manage'), false)) then
    raise exception 'not allowed to manage consent purposes' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  elsif not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role restores a system purpose' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."consent_purposes" x set
    "updated_at" = now(),
    "archived_at" = null
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."restore_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_consent_purpose"(uuid) to authenticated, service_role;

-- The purposes an organization asks consent for: its own and the system ones,
-- by key, the newest version first.
create or replace function "better_supabase"."list_consent_purposes"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."key", x."created_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_purposes" x
    where (x."org_id" = list_consent_purposes.tenant or x."org_id" is null)
      and (coalesce(list_consent_purposes.include_archived, false) or x."archived_at" is null)
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_consent_purposes"(uuid, boolean) to authenticated, service_role;

-- The purposes as a keyset page: the organization's own and the system ones, by key, the newest version first (ADR 1077). filters is { key, legalBasis (each a value or a list), archived, search (key and title), sort (key, createdAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_consent_purposes"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_consent_purposes.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or page_consent_purposes.tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'not a member of this organization' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('legalBasis') then
      raise exception 'facet is one of legalBasis' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'legalBasis' then (x."legal_basis"::text)::text end) as v
      from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'createdAt') then
    raise exception 'sort is one of key, createdAt' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" >= (v_after ->> 0)::text
          and (
            (x."key" > (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."key")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (
          x."key" <= (v_after ->> 0)::text
          and (
            (x."key" < (v_after ->> 0)::text)
            or (x."key" = (v_after ->> 0)::text and x."created_at" < (v_after ->> 1)::timestamptz)
            or (x."key" = (v_after ->> 0)::text and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."key" desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'key', x."key", 'title', x."title", 'description', x."description", 'legalBasis', x."legal_basis", 'version', x."version", 'requiresSignature', x."requires_signature", 'validMonths', x."valid_months", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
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
      select 1 from "better_supabase"."consent_purposes" x
      where (x."org_id" = page_consent_purposes.tenant or x."org_id" is null)
        and (
      not (
        v_filters -> 'key' is not null
        and jsonb_typeof(v_filters -> 'key') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'key') = 'array'
          and jsonb_array_length(v_filters -> 'key') = 0
        )
      )
      or (x."key")::text = any((case
        when jsonb_typeof(v_filters -> 'key') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'key'))
        else array[v_filters ->> 'key']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'legalBasis' is not null
        and jsonb_typeof(v_filters -> 'legalBasis') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'legalBasis') = 'array'
          and jsonb_array_length(v_filters -> 'legalBasis') = 0
        )
      )
      or x."legal_basis"::text = any((case
        when jsonb_typeof(v_filters -> 'legalBasis') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'legalBasis'))
        else array[v_filters ->> 'legalBasis']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."key" ilike v_search or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_consent_purposes"(uuid, jsonb) to authenticated, service_role;

-- One purpose, or a not-found error. Any member of the organization reads its own and the system purposes.
create or replace function "better_supabase"."get_consent_purpose"(purpose_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consent_purposes"%rowtype;
begin
  select * into v_row from "better_supabase"."consent_purposes" x where x."id" = get_consent_purpose.purpose_id;
  if not found then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_row."org_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_row."org_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'consent purpose not found' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'title', v_row."title", 'description', v_row."description", 'legalBasis', v_row."legal_basis", 'version', v_row."version", 'requiresSignature', v_row."requires_signature", 'validMonths', v_row."valid_months", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_consent_purpose"(uuid) from public, anon;
grant execute on function "better_supabase"."get_consent_purpose"(uuid) to authenticated, service_role;

-- Records a decision on a purpose for record subject_type/subject_id: status
-- granted or refused. A representative names the contact who decided. The
-- decision ends the grant it replaces. evidence is { signatureId,
-- submissionId, attachmentId }; a purpose that requires a signature needs
-- signatureId to grant.
create or replace function "better_supabase"."record_consent"(
  subject_type text,
  subject_id text,
  purpose_key text,
  status text,
  given_by text default 'self',
  given_by_contact_id uuid default null,
  expires_at timestamptz default null,
  scope jsonb default '{}'::jsonb,
  evidence jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_purpose "better_supabase"."consent_purposes";
  v_row "better_supabase"."consents";
  v_given_by text := coalesce(record_consent.given_by, 'self');
  v_contact uuid := record_consent.given_by_contact_id;
  v_scope jsonb := coalesce(record_consent.scope, '{}'::jsonb);
  v_evidence jsonb := coalesce(record_consent.evidence, '{}'::jsonb);
  v_until timestamptz := record_consent.expires_at;
  v_signature uuid;
  v_submission uuid;
  v_attachment uuid;
  v_representative uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  v_tenant := (null::text)::uuid;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record consent for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent.subject_type, record_consent.subject_id, 'read'), false))) then
    v_representative := null::uuid;
    if v_representative is not null then
      v_given_by := 'representative';
      v_contact := v_representative;
    else
      v_given_by := 'self';
      v_contact := null;
    end if;
  end if;
  if record_consent.status is null or record_consent.status not in ('granted', 'refused') then
    raise exception 'status is granted or refused; withdraw_consent withdraws a consent' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  -- An agent may refuse or withdraw for the person, never agree for them.
  if record_consent.status = 'granted' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  if v_given_by not in ('self', 'representative') then
    raise exception 'given_by is self or representative' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'self' and v_contact is not null then
    raise exception 'only a representative''s consent names a contact' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if v_given_by = 'representative' then
    if v_contact is null then
      raise exception 'a representative''s consent names the contact who gave it' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
    if not true then
      raise exception 'the contact doesn''t represent this record with authority to act' using errcode = '22023', hint = 'CONSENT_INVALID';
    end if;
  end if;
  if jsonb_typeof(v_scope) <> 'object' or jsonb_typeof(v_evidence) <> 'object' then
    raise exception 'scope and evidence are JSON objects' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = record_consent.purpose_key
    and (x."org_id" = v_tenant or x."org_id" is null)
    and x."archived_at" is null
  order by (x."org_id" is null), x."created_at" desc, x."id"
  limit 1;
  if not found then
    if exists (
      select 1 from "better_supabase"."consent_purposes" x
      where x."key" = record_consent.purpose_key and (x."org_id" = v_tenant or x."org_id" is null)
    ) then
      raise exception 'the consent purpose is archived' using errcode = '22023', hint = 'CONSENT_PURPOSE_ARCHIVED';
    end if;
    raise exception 'no such consent purpose' using errcode = 'P0002', hint = 'CONSENT_PURPOSE_NOT_FOUND';
  end if;
  if v_evidence ? 'signatureId' and not pg_input_is_valid(v_evidence ->> 'signatureId', 'uuid') then
    raise exception 'evidence.signatureId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_signature := (v_evidence ->> 'signatureId')::uuid;
  if v_evidence ? 'submissionId' and not pg_input_is_valid(v_evidence ->> 'submissionId', 'uuid') then
    raise exception 'evidence.submissionId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_submission := (v_evidence ->> 'submissionId')::uuid;
  if v_evidence ? 'attachmentId' and not pg_input_is_valid(v_evidence ->> 'attachmentId', 'uuid') then
    raise exception 'evidence.attachmentId is not a uuid' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  v_attachment := (v_evidence ->> 'attachmentId')::uuid;
  if record_consent.status = 'granted' and v_purpose."requires_signature" and v_signature is null then
    raise exception 'this purpose needs a signature to grant consent' using errcode = '22023', hint = 'CONSENT_SIGNATURE_REQUIRED';
  end if;
  if record_consent.status = 'refused' then
    v_until := null;
  elsif v_until is null and v_purpose."valid_months" is not null then
    v_until := now() + make_interval(months => v_purpose."valid_months");
  end if;
  if v_until is not null and v_until <= now() then
    raise exception 'expires_at is in the past' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_record"(uuid, text, text, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid, $5::text)', v_hook::oid::regproc)
        using v_tenant, record_consent.subject_type, record_consent.subject_id, v_purpose."id", record_consent.status;
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(), "withdrawn_reason" = 'superseded'
  where x."subject_type" = record_consent.subject_type and x."subject_id" = record_consent.subject_id
    and x."org_id" = v_tenant and x."status" = 'granted'
    and x."purpose_id" in (
      select y."id" from "better_supabase"."consent_purposes" y
      where y."key" = v_purpose."key" and (y."org_id" = v_tenant or y."org_id" is null)
    );
  insert into "better_supabase"."consents" ("org_id", "purpose_id", "subject_type", "subject_id", "given_by", "given_by_contact_id", "grantor_id", "status", "scope", "expires_at", "signature_id", "submission_id", "attachment_id", "created_by")
  values (v_tenant, v_purpose."id", record_consent.subject_type, record_consent.subject_id, v_given_by, v_contact, auth.uid(), record_consent.status, v_scope, v_until, v_signature, v_submission, v_attachment, auth.uid())
  returning * into v_row;
  if record_consent.status = 'granted' then
    null;
  else
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_record"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."record_consent"(text, text, text, text, text, uuid, timestamptz, jsonb, jsonb) to authenticated, service_role;

-- Withdraws a granted consent. The service role, members with
-- consents.record who read the record, the record's own guest, a
-- representative with authority to act and whoever recorded it may withdraw.
create or replace function "better_supabase"."withdraw_consent"(consent_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_reason text := nullif(trim(withdraw_consent.reason), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = withdraw_consent.consent_id for update;
  if not found then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."org_id", 'consents.record'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false) or coalesce(v_row."grantor_id" = auth.uid(), false)) then
    if (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."org_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
      raise exception 'not allowed to withdraw this consent' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
    end if;
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  if v_row."status" = 'withdrawn' then
    raise exception 'the consent is already withdrawn' using errcode = '22023', hint = 'CONSENT_ALREADY_WITHDRAWN';
  end if;
  if v_row."status" <> 'granted' then
    raise exception 'only a granted consent can be withdrawn' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  if length(v_reason) > 1000 then
    raise exception 'a reason is at most 1000 characters' using errcode = '22023', hint = 'CONSENT_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  update "better_supabase"."consents" x set
    "status" = 'withdrawn',
    "withdrawn_at" = now(),
    "withdrawn_reason" = v_reason
  where x."id" = v_row."id"
  returning * into v_row;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_consent_withdraw"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'purposeId', v_row."purpose_id", 'purposeKey', v_purpose."key", 'purposeTitle', v_purpose."title", 'purposeVersion', v_purpose."version", 'legalBasis', v_purpose."legal_basis", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'givenBy', v_row."given_by", 'givenByContactId', v_row."given_by_contact_id", 'givenByUserId', v_row."grantor_id", 'status', v_row."status", 'scope', coalesce(v_row."scope", '{}'::jsonb), 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'withdrawnReason', v_row."withdrawn_reason", 'signatureId', v_row."signature_id", 'submissionId', v_row."submission_id", 'attachmentId', v_row."attachment_id", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'active', (v_row."status" = 'granted' and (v_row."expires_at" is null or v_row."expires_at" > now())));
end;
$$;
revoke execute on function "better_supabase"."withdraw_consent"(uuid, text) from public, anon;
grant execute on function "better_supabase"."withdraw_consent"(uuid, text) to authenticated, service_role;

-- Whether record subject_type/subject_id has a consent in force for the
-- current version of purpose_key: granted and not past expires_at. False for
-- a caller who can't read the record's consents.
create or replace function "better_supabase"."consent_active"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_purpose uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(consent_active.subject_type, consent_active.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return false;
  end if;
  select x."id" into v_purpose from "better_supabase"."consent_purposes" x
  where x."key" = consent_active.purpose_key
    and (x."org_id" = v_tenant or x."org_id" is null)
    and x."archived_at" is null
  order by (x."org_id" is null), x."created_at" desc, x."id"
  limit 1;
  return v_purpose is not null and exists (
    select 1 from "better_supabase"."consents" x
    where x."org_id" = v_tenant and x."purpose_id" = v_purpose
      and x."subject_type" = consent_active.subject_type and x."subject_id" = consent_active.subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_active"(text, text, text) from public, anon;
grant execute on function "better_supabase"."consent_active"(text, text, text) to authenticated, service_role;

-- The consents of a record: the latest decision per purpose key, or with
-- include_history every decision, the newest first.
create or replace function "better_supabase"."list_consents"(subject_type text, subject_id text, include_history boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consents.subject_type, list_consents.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consents of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(l.item order by l.key, l.created desc, l.id), '[]'::jsonb)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'purposeId', x."purpose_id", 'purposeKey', y."key", 'purposeTitle', y."title", 'purposeVersion', y."version", 'legalBasis', y."legal_basis", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'givenBy', x."given_by", 'givenByContactId', x."given_by_contact_id", 'givenByUserId', x."grantor_id", 'status', x."status", 'scope', coalesce(x."scope", '{}'::jsonb), 'grantedAt', x."granted_at", 'validUntil', x."expires_at", 'withdrawnAt', x."withdrawn_at", 'withdrawnReason', x."withdrawn_reason", 'signatureId', x."signature_id", 'submissionId', x."submission_id", 'attachmentId', x."attachment_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'active', (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))) as item, y."key" as key, x."created_at" as created, x."id" as id,
        row_number() over (partition by y."key" order by x."created_at" desc, x."id" desc) as n
      from "better_supabase"."consents" x
      join "better_supabase"."consent_purposes" y on y."id" = x."purpose_id"
      where x."org_id" = v_tenant
        and x."subject_type" = list_consents.subject_type and x."subject_id" = list_consents.subject_id
    ) l
    where coalesce(list_consents.include_history, false) or l.n = 1
  );
end;
$$;
revoke execute on function "better_supabase"."list_consents"(text, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_consents"(text, text, boolean) to authenticated, service_role;

-- Marks every granted consent past expires_at expired and records
-- consent.expired for each. Run it on a schedule; returns how many expired.
create or replace function "better_supabase"."expire_consents"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_count integer := 0;
begin
  for v_row in
    update "better_supabase"."consents" x set "status" = 'expired'
    where x."status" = 'granted' and x."expires_at" <= now()
    returning x.*
  loop
    select * into v_purpose from "better_supabase"."consent_purposes" y where y."id" = v_row."purpose_id";
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_consents"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_consents"() to service_role;

-- Parses the core and Disclosed Vendors segments of an IAB TCF v2 TC string.
create or replace function "better_supabase"."parse_tc_string"(tc_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_core text := split_part(coalesce(tc_string, ''), '.', 1);
  v_bits text := '';
  v_segment text;
  v_vendors varbit;
  v_max integer;
  v_at integer;
  v_first integer;
  v_last integer;
  v_ranges int4multirange;
  i integer;
begin
  if v_core !~ '^[A-Za-z0-9_-]{36,}$' then
    raise exception 'a TC string is base64url text of at least 36 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_core) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_core, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 213 then
    raise exception 'the TC string is shorter than a core segment' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if substring(v_bits from 1 for 6)::bit(6)::bigint <> 2 then
    raise exception 'only TCF v2 TC strings are supported' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- TCF v2.2 is policy version 4; the IAB stopped accepting earlier strings.
  if substring(v_bits from 133 for 6)::bit(6)::bigint < 4 then
    raise exception 'the TC string is older than TCF v2.2 (policy version 4)' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  -- The other segments follow in any order; the first 3 bits are the type, and
  -- 1 is Disclosed Vendors. TCF v2.3 made that segment mandatory.
  foreach v_segment in array (string_to_array(tc_string, '.'))[2:] loop
    if v_segment !~ '^[A-Za-z0-9_-]+$' then
      raise exception 'a TC string segment is base64url text' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    continue when (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', left(v_segment, 1)) - 1) >> 3 <> 1;
    select string_agg((strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', c) - 1)::bit(6)::text, '' order by n)::varbit into v_vendors
    from string_to_table(v_segment, null) with ordinality as t(c, n);
    if length(v_vendors) < 20 then
      raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_max := substring(v_vendors from 4 for 16)::bit(16)::integer;
    if get_bit(v_vendors, 19) = 0 then
      if length(v_vendors) < 20 + v_max then
        raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
      end if;
      select range_agg(int4range(k, k, '[]')) into v_ranges
      from generate_series(1, v_max) k where get_bit(v_vendors, 19 + k) = 1;
    else
      v_at := 33;
      for i in 1 .. substring(v_vendors from 21 for 12)::bit(12)::integer loop
        if length(v_vendors) < v_at + 16 then
          raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_first := substring(v_vendors from v_at + 1 for 16)::bit(16)::integer;
        v_last := v_first;
        if get_bit(v_vendors, v_at - 1) = 1 then
          if length(v_vendors) < v_at + 32 then
            raise exception 'the Disclosed Vendors segment is too short' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
          end if;
          v_last := substring(v_vendors from v_at + 17 for 16)::bit(16)::integer;
          v_at := v_at + 16;
        end if;
        v_at := v_at + 17;
        if v_first < 1 or v_last < v_first then
          raise exception 'a Disclosed Vendors range starts after it ends' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
        end if;
        v_ranges := coalesce(v_ranges, '{}') + int4multirange(int4range(v_first, v_last, '[]'));
      end loop;
    end if;
    v_ranges := coalesce(v_ranges, '{}');
  end loop;
  return jsonb_build_object(
    'version', substring(v_bits from 1 for 6)::bit(6)::bigint,
    'created', to_jsonb(to_timestamp(substring(v_bits from 7 for 36)::bit(36)::bigint / 10.0)),
    'lastUpdated', to_jsonb(to_timestamp(substring(v_bits from 43 for 36)::bit(36)::bigint / 10.0)),
    'cmpId', substring(v_bits from 79 for 12)::bit(12)::bigint,
    'cmpVersion', substring(v_bits from 91 for 12)::bit(12)::bigint,
    'consentScreen', substring(v_bits from 103 for 6)::bit(6)::bigint,
    'consentLanguage', chr(65 + (substring(v_bits from 109 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 115 for 6)::bit(6)::int)),
    'vendorListVersion', substring(v_bits from 121 for 12)::bit(12)::bigint,
    'tcfPolicyVersion', substring(v_bits from 133 for 6)::bit(6)::bigint,
    'tcfV22', substring(v_bits from 133 for 6)::bit(6)::bigint >= 4,
    'isServiceSpecific', substring(v_bits from 139 for 1) = '1',
    'useNonStandardTexts', substring(v_bits from 140 for 1) = '1',
    'specialFeatureOptIns', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 12) k where substring(v_bits from 140 + k for 1) = '1'),
    'purposesConsent', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 152 + k for 1) = '1'),
    'purposesLiTransparency', (select coalesce(jsonb_agg(k order by k), '[]'::jsonb) from generate_series(1, 24) k where substring(v_bits from 176 + k for 1) = '1'),
    'purposeOneTreatment', substring(v_bits from 201 for 1) = '1',
    'publisherCc', chr(65 + (substring(v_bits from 202 for 6)::bit(6)::int)) || chr(65 + (substring(v_bits from 208 for 6)::bit(6)::int)),
    'disclosedVendors', case when v_ranges is not null then (
      select coalesce(jsonb_agg(jsonb_build_array(lower(r), upper(r) - 1) order by lower(r)), '[]'::jsonb) from unnest(v_ranges) r
    ) end
  );
end;
$$;
revoke execute on function "better_supabase"."parse_tc_string"(text) from public, anon, authenticated;

-- Reads the header of a GPP string and keeps its sections.
create or replace function "better_supabase"."parse_gpp_string"(gpp_string text)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_header text := split_part(coalesce(gpp_string, ''), '~', 1);
  v_bits text := '';
  i integer;
  v_sections jsonb;
begin
  if v_header !~ '^[A-Za-z0-9_-]{4,}$' then
    raise exception 'a GPP string starts with a base64url header' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  for i in 1 .. length(v_header) loop
    v_bits := v_bits || (strpos('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', substr(v_header, i, 1)) - 1)::bit(6)::text;
  end loop;
  if length(v_bits) < 12 or substring(v_bits from 1 for 6)::bit(6)::int <> 3 then
    raise exception 'the GPP header has type 3' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  select coalesce(jsonb_agg(s order by n), '[]'::jsonb) into v_sections
  from unnest(string_to_array(gpp_string, '~')) with ordinality as t(s, n)
  where n > 1;
  return jsonb_build_object(
    'type', substring(v_bits from 1 for 6)::bit(6)::int,
    'version', substring(v_bits from 7 for 6)::bit(6)::int,
    'sections', v_sections
  );
end;
$$;
revoke execute on function "better_supabase"."parse_gpp_string"(text) from public, anon, authenticated;

-- Records a signal for record subject_type/subject_id as consent evidence.
-- kind gpc: value is the Sec-GPC header value, 1, and purpose_keys names the
-- purposes it opts out of; each gets a refused consent. kind tcf or gpp: value
-- is the string, parsed and kept; consent_id optionally ties it to a consent
-- of the same record. The raw value is kept either way.
create or replace function "better_supabase"."record_consent_signal"(
  subject_type text,
  subject_id text,
  kind text,
  value text,
  purpose_keys text[] default '{}',
  consent_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
  v_value text := trim(coalesce(record_consent_signal.value, ''));
  v_keys text[] := coalesce(record_consent_signal.purpose_keys, '{}');
  v_parsed jsonb;
  v_key text;
  v_ids uuid[] := '{}';
  v_decision jsonb;
  v_row "better_supabase"."consent_signals";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.record'), false) and coalesce("better_supabase"."can_subject"(record_consent_signal.subject_type, record_consent_signal.subject_id, 'read'), false))
      or false
      or false) then
    raise exception 'not allowed to record a consent signal for this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  if record_consent_signal.kind is null or record_consent_signal.kind not in ('gpc', 'tcf', 'gpp') then
    raise exception 'kind is gpc, tcf or gpp' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if length(v_value) not between 1 and 8192 then
    raise exception 'value is 1 to 8192 characters' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
  end if;
  if record_consent_signal.kind = 'gpc' then
    if v_value <> '1' then
      raise exception 'the Sec-GPC header is 1 when the person opts out' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if cardinality(v_keys) = 0 then
      raise exception 'purpose_keys names the purposes the signal opts out of' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    if record_consent_signal.consent_id is not null then
      raise exception 'a Sec-GPC signal creates its own consents' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := jsonb_build_object('header', 'Sec-GPC', 'optOut', true, 'purposeKeys', to_jsonb(v_keys));
    foreach v_key in array v_keys loop
      v_decision := "better_supabase"."record_consent"(record_consent_signal.subject_type, record_consent_signal.subject_id, v_key, 'refused');
      v_ids := v_ids || (v_decision ->> 'id')::uuid;
    end loop;
  else
    if cardinality(v_keys) > 0 then
      raise exception 'purpose_keys applies to a Sec-GPC signal only' using errcode = '22023', hint = 'CONSENT_SIGNAL_INVALID';
    end if;
    v_parsed := case record_consent_signal.kind
      when 'tcf' then "better_supabase"."parse_tc_string"(v_value)
      else "better_supabase"."parse_gpp_string"(v_value)
    end;
    if record_consent_signal.consent_id is not null then
      if not exists (
        select 1 from "better_supabase"."consents" x
        where x."id" = record_consent_signal.consent_id and x."org_id" = v_tenant
          and x."subject_type" = record_consent_signal.subject_type and x."subject_id" = record_consent_signal.subject_id
      ) then
        raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
      end if;
      v_ids := array[record_consent_signal.consent_id];
    end if;
  end if;
  insert into "better_supabase"."consent_signals" ("org_id", "subject_type", "subject_id", "kind", "raw", "parsed", "consent_ids", "created_by")
  values (v_tenant, record_consent_signal.subject_type, record_consent_signal.subject_id, record_consent_signal.kind, v_value, v_parsed, v_ids, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'kind', v_row."kind", 'raw', v_row."raw", 'parsed', v_row."parsed", 'consentIds', to_jsonb(v_row."consent_ids"), 'receivedAt', v_row."received_at");
end;
$$;
revoke execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) from public, anon;
grant execute on function "better_supabase"."record_consent_signal"(text, text, text, text, text[], uuid) to authenticated, service_role;

-- The signals recorded for a record, the newest first.
create or replace function "better_supabase"."list_consent_signals"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_signals.subject_type, list_consent_signals.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent signals of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'kind', x."kind", 'raw', x."raw", 'parsed', x."parsed", 'consentIds', to_jsonb(x."consent_ids"), 'receivedAt', x."received_at") order by x."received_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_signals" x
    where x."org_id" = v_tenant
      and x."subject_type" = list_consent_signals.subject_type and x."subject_id" = list_consent_signals.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_signals"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_signals"(text, text) to authenticated, service_role;

-- Issues the receipt for a consent decision: who, what, when, on which
-- purpose version and with which evidence, plus the SHA-256 of its text. The
-- same consent and status give the same receipt back; a withdrawal is a
-- second receipt.
create or replace function "better_supabase"."issue_consent_receipt"(consent_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."consents";
  v_purpose "better_supabase"."consent_purposes";
  v_receipt "better_supabase"."consent_receipts";
  v_id uuid := gen_random_uuid();
  v_issued timestamptz := now();
  v_doc jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."consents" x where x."id" = issue_consent_receipt.consent_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_row."org_id", 'consents.read'), false) and coalesce("better_supabase"."can_subject"(v_row."subject_type", v_row."subject_id", 'read'), false))
      or false
      or false
      or false) then
    raise exception 'no such consent' using errcode = 'P0002', hint = 'CONSENT_NOT_FOUND';
  end if;
  select * into v_receipt from "better_supabase"."consent_receipts" x where x."consent_id" = v_row."id" and x."status" = v_row."status";
  if found then
    return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
  end if;
  select * into v_purpose from "better_supabase"."consent_purposes" x where x."id" = v_row."purpose_id";
  v_doc := jsonb_build_object(
    'format', 'better-supabase/consent-receipt@1',
    'receiptId', v_id,
    'issuedAt', v_issued,
    'organizationId', v_row."org_id",
    'subject', jsonb_build_object('type', v_row."subject_type", 'id', v_row."subject_id"),
    'purpose', jsonb_build_object('key', v_purpose."key", 'title', v_purpose."title", 'version', v_purpose."version", 'legalBasis', v_purpose."legal_basis"),
    'consent', jsonb_build_object('id', v_row."id", 'status', v_row."status", 'givenBy', v_row."given_by", 'grantedAt', v_row."granted_at", 'validUntil', v_row."expires_at", 'withdrawnAt', v_row."withdrawn_at", 'scope', coalesce(v_row."scope", '{}'::jsonb)),
    'evidence', jsonb_build_object(
      'signatureId', v_row."signature_id",
      'submissionId', v_row."submission_id",
      'attachmentId', v_row."attachment_id",
      'signals', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'kind', y."kind", 'receivedAt', y."received_at") order by y."received_at", y."id"), '[]'::jsonb) from "better_supabase"."consent_signals" y where v_row."id" = any(y."consent_ids"))
    )
  );
  insert into "better_supabase"."consent_receipts" ("id", "org_id", "subject_type", "subject_id", "consent_id", "status", "receipt", "digest", "issued_at")
  values (v_id, v_row."org_id", v_row."subject_type", v_row."subject_id", v_row."id", v_row."status", v_doc, encode(sha256(convert_to(v_doc::text, 'UTF8')), 'hex'), v_issued)
  returning * into v_receipt;
  null;
  return (v_receipt."receipt" || jsonb_build_object('digest', v_receipt."digest"));
end;
$$;
revoke execute on function "better_supabase"."issue_consent_receipt"(uuid) from public, anon;
grant execute on function "better_supabase"."issue_consent_receipt"(uuid) to authenticated, service_role;

-- The receipts of a record's consents, the newest first.
create or replace function "better_supabase"."list_consent_receipts"(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(list_consent_receipts.subject_type, list_consent_receipts.subject_id, 'read'), false))
      or false
      or false
      or false) then
    raise exception 'not allowed to read the consent receipts of this record' using errcode = '42501', hint = 'CONSENT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg((x."receipt" || jsonb_build_object('digest', x."digest")) order by x."issued_at" desc, x."id"), '[]'::jsonb)
    from "better_supabase"."consent_receipts" x
    where x."org_id" = v_tenant
      and x."subject_type" = list_consent_receipts.subject_type and x."subject_id" = list_consent_receipts.subject_id
  );
end;
$$;
revoke execute on function "better_supabase"."list_consent_receipts"(text, text) from public, anon;
grant execute on function "better_supabase"."list_consent_receipts"(text, text) to authenticated, service_role;


-- Whether a send for purpose_key to record subject_type/subject_id of tenant
-- has to wait: the purpose is a current purpose of the organization (or a
-- system purpose) whose lawful basis is consent, and no consent is in force.
-- False for an unknown or archived purpose and for any other lawful basis.
-- Called by the sends of other blocks, so it is not part of the Data API.
create or replace function "better_supabase"."consent_missing"(tenant uuid, subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_purpose uuid;
  v_basis text;
begin
  if purpose_key is null or tenant is null then
    return false;
  end if;
  select x."id", x."legal_basis"::text into v_purpose, v_basis from "better_supabase"."consent_purposes" x
  where x."key" = purpose_key
    and (x."org_id" = tenant or x."org_id" is null)
    and x."archived_at" is null
  order by (x."org_id" is null), x."created_at" desc, x."id"
  limit 1;
  if v_purpose is null or v_basis <> 'consent' then
    return false;
  end if;
  return not exists (
    select 1 from "better_supabase"."consents" x
    where x."org_id" = tenant and x."purpose_id" = v_purpose
      and x."subject_type" = subject_type and x."subject_id" = subject_id
      and (x."status" = 'granted' and (x."expires_at" is null or x."expires_at" > now()))
  );
end;
$$;
revoke execute on function "better_supabase"."consent_missing"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."consent_missing"(uuid, text, text, text) to service_role;

-- Whether a send for purpose_key to record subject_type/subject_id has to wait
-- for consent (see consent_missing). True for a caller who can't read the
-- record's consents, so a gate never opens by mistake.
create or replace function "better_supabase"."requires_consent"(subject_type text, subject_id text, purpose_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant uuid := (null::text)::uuid;
begin
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
      or (coalesce(better_supabase.can('tenant', v_tenant, 'consents.read'), false) and coalesce("better_supabase"."can_subject"(requires_consent.subject_type, requires_consent.subject_id, 'read'), false))
      or false
      or false
      or false) then
    return true;
  end if;
  return "better_supabase"."consent_missing"(v_tenant, subject_type, subject_id, purpose_key);
end;
$$;
revoke execute on function "better_supabase"."requires_consent"(text, text, text) from public, anon;
grant execute on function "better_supabase"."requires_consent"(text, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."consent_purposes" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" is null or "org_id" = any(array(select better_supabase.member_organization_ids())))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_purposes" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_purposes" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_purposes" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consents" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("grantor_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consents" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consents" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consents" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_signals" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
    or ("created_by" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_signals" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_signals" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_signals" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."consent_receipts" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('consents.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."consent_receipts" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."consent_receipts" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."consent_receipts" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."consent_purposes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_148_consents.sql
-- better-supabase module: consents
-- @bsb-block-data consents
-- @bsb-hash sha256:75bbd3251d7271aedc139089507b6011d9694a53e34c5e5b8cc42ccd7a84baf2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('consents', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
