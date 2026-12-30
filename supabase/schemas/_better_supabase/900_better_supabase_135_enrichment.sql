-- better-supabase module: enrichment
-- @bsb-block enrichment@1 managed
-- @bsb-hash sha256:bdf6285ac6fa2bd256a855ae12fb010f983089fa8f135a53117e15a8ad98dc44
-- Company and person data from an enrichment provider, such as a company's industry and size or a person's title: one result per provider, the empty columns a match fills, and a list of the records due for a cron.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Enrichment: what a provider returned for a company or a person, one result
-- per provider, and the empty columns a match filled.
create table "better_supabase"."enrichments" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "company_id"   uuid        references "better_supabase"."companies" ("id") on delete cascade,
  "person_id"    uuid        references "better_supabase"."people" ("id") on delete cascade,
  "provider"     text        not null constraint bsb_enrichments_provider_check
    check ("provider" ~ '^[a-z][a-z0-9_-]{0,62}$'),
  "status"       text        not null constraint bsb_enrichments_status_check
    check ("status" in ('matched', 'not_found')),
  "data"         jsonb       not null default '{}'::jsonb constraint bsb_enrichments_data_check
    check (jsonb_typeof("data") = 'object'),
  "filled"       text[]      not null default '{}',
  "fetched_at"   timestamptz not null default now(),
  "requested_by" uuid        references auth.users (id) on delete set null,
  constraint bsb_enrichments_check check (num_nonnulls("company_id", "person_id") = 1),
  constraint enrichments_company_provider_key unique ("company_id", "provider"),
  constraint enrichments_person_provider_key unique ("person_id", "provider")
);

create index enrichments_tenant_idx on "better_supabase"."enrichments" ("tenant_id", "fetched_at");

create index enrichments_requested_by_idx on "better_supabase"."enrichments" ("requested_by")
  where "requested_by" is not null;

alter table "better_supabase"."enrichments"
  enable row level security;

revoke all on "better_supabase"."enrichments" from public, anon, authenticated;

grant select on "better_supabase"."enrichments" to authenticated;

grant all on "better_supabase"."enrichments" to service_role;

create policy bsb_enrichments_read on "better_supabase"."enrichments"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrichment.read'))));

-- What a provider looks up for one company or person: its name and the
-- domain, website or email it can be matched by. Needs enrichment.run.
create or replace function "better_supabase"."enrichment_target" (
  subject_type text,
  subject_id   uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_target jsonb;
begin
  if enrichment_target.subject_type = 'company' then
    select jsonb_build_object('kind', 'company', 'organizationId', c."tenant_id", 'subjectType', 'company', 'subjectId', c."id", 'name', c."name", 'domain', c."domain", 'website', c."website") into v_target from "better_supabase"."companies" c
    where c."id" = enrichment_target.subject_id and c."archived_at" is null;
  elsif enrichment_target.subject_type = 'person' then
    select jsonb_build_object('kind', 'person', 'organizationId', p."tenant_id", 'subjectType', 'person', 'subjectId', p."id", 'name', p."name", 'email', p."email", 'phone', p."phone", 'title', p."title", 'companyDomain', (
    select c."domain" from "better_supabase"."company_people" l
    join "better_supabase"."companies" c on c."id" = l."company_id"
    where l."person_id" = p."id" and c."archived_at" is null
    order by l."is_primary" desc, l."created_at"
    limit 1)) into v_target from "better_supabase"."people" p
    where p."id" = enrichment_target.subject_id and p."archived_at" is null;
  else
    raise exception 'subject_type must be the company or the person type' using errcode = '22023', hint = 'ENRICHMENT_SUBJECT_UNKNOWN';
  end if;
  if v_target is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', (v_target ->> 'organizationId')::uuid, 'enrichment.run'), false)) then
    raise exception 'No company or person you can enrich has this id' using errcode = 'P0002', hint = 'ENRICHMENT_NOT_FOUND';
  end if;
  return v_target;
end;
$$;

revoke execute on function "better_supabase"."enrichment_target"(text, uuid) from public, anon;

grant execute
  on function "better_supabase"."enrichment_target"(text, uuid)
  to authenticated, service_role;

-- Stores what a provider returned for a company or person. result is
-- { status: 'matched' | 'not_found', data }. With fill, a match fills the
-- record's empty columns: a company's domain and website, a person's phone
-- and title. A domain another active company holds is left out. Returns the
-- stored result.
create or replace function "better_supabase"."record_enrichment" (
  subject_type text,
  subject_id   uuid,
  provider     text,
  result       jsonb,
  fill         boolean default true
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid;
  v_company "better_supabase"."companies";
  v_person "better_supabase"."people";
  v_row "better_supabase"."enrichments";
  v_status text;
  v_data jsonb;
  v_filled text[] := '{}';
  v_domain text;
  v_website text;
  v_phone text;
  v_title text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if jsonb_typeof(result) is distinct from 'object' then
    raise exception 'result must be an object' using errcode = '22023', hint = 'ENRICHMENT_INVALID';
  end if;
  v_status := result ->> 'status';
  if v_status is null or v_status not in ('matched', 'not_found') then
    raise exception 'result.status must be matched or not_found' using errcode = '22023', hint = 'ENRICHMENT_INVALID';
  end if;
  v_data := case when v_status = 'matched' then coalesce(result -> 'data', '{}'::jsonb) else '{}'::jsonb end;
  if jsonb_typeof(v_data) is distinct from 'object' then
    raise exception 'result.data must be an object' using errcode = '22023', hint = 'ENRICHMENT_INVALID';
  end if;
  if record_enrichment.provider is null or record_enrichment.provider !~ '^[a-z][a-z0-9_-]{0,62}$' then
    raise exception 'provider must be a lowercase name' using errcode = '22023', hint = 'ENRICHMENT_INVALID';
  end if;
  if record_enrichment.subject_type = 'company' then
    select * into v_company from "better_supabase"."companies" c
    where c."id" = record_enrichment.subject_id and c."archived_at" is null for update;
    v_tenant := v_company."tenant_id";
  elsif record_enrichment.subject_type = 'person' then
    select * into v_person from "better_supabase"."people" p
    where p."id" = record_enrichment.subject_id and p."archived_at" is null for update;
    v_tenant := v_person."tenant_id";
  else
    raise exception 'subject_type must be the company or the person type' using errcode = '22023', hint = 'ENRICHMENT_SUBJECT_UNKNOWN';
  end if;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'enrichment.run'), false)) then
    raise exception 'No company or person you can enrich has this id' using errcode = 'P0002', hint = 'ENRICHMENT_NOT_FOUND';
  end if;
  if v_status = 'matched' and coalesce(record_enrichment.fill, true) then
    if v_company."id" is not null then
      v_domain := lower(nullif(trim(v_data ->> 'domain'), ''));
      if v_company."domain" is null and v_domain ~ '^[a-z0-9.-]+\.[a-z]{2,}$'
        and not exists (
          select 1 from "better_supabase"."companies" c
          where c."tenant_id" = v_tenant and c."domain" = v_domain and c."archived_at" is null
        ) then
        v_filled := v_filled || 'domain'::text;
      else
        v_domain := null;
      end if;
      v_website := nullif(trim(v_data ->> 'website'), '');
      if v_company."website" is null and length(v_website) <= 2048 then
        v_filled := v_filled || 'website'::text;
      else
        v_website := null;
      end if;
      if cardinality(v_filled) > 0 then
        update "better_supabase"."companies" c set
          "domain" = coalesce(c."domain", v_domain),
          "website" = coalesce(c."website", v_website),
          "updated_at" = now()
        where c."id" = v_company."id";
      end if;
    else
      -- Stored in E.164 like every other write; a number that is still not
      -- E.164 after normalizing (a local one without its country) is left out.
      v_phone := nullif(regexp_replace(regexp_replace(trim(v_data ->> 'phone'), '[[:space:]().-]', '', 'g'), '^00', '+'), '');
      if v_person."phone" is null and v_phone ~ '^\+[1-9][0-9]{1,14}$' then
        v_filled := v_filled || 'phone'::text;
      else
        v_phone := null;
      end if;
      v_title := nullif(trim(v_data ->> 'title'), '');
      if v_person."title" is null and length(v_title) <= 300 then
        v_filled := v_filled || 'title'::text;
      else
        v_title := null;
      end if;
      if cardinality(v_filled) > 0 then
        update "better_supabase"."people" p set
          "phone" = coalesce(p."phone", v_phone),
          "title" = coalesce(p."title", v_title),
          "updated_at" = now()
        where p."id" = v_person."id";
      end if;
    end if;
  end if;
  if v_company."id" is not null then
    insert into "better_supabase"."enrichments" ("tenant_id", "company_id", "provider", "status", "data", "filled", "requested_by")
    values (v_tenant, record_enrichment.subject_id, record_enrichment.provider, v_status, v_data, v_filled, auth.uid())
    on conflict on constraint enrichments_company_provider_key do update set
      "status" = excluded."status",
      "data" = excluded."data",
      "filled" = excluded."filled",
      "fetched_at" = now(),
      "requested_by" = excluded."requested_by"
    returning * into v_row;
  else
    insert into "better_supabase"."enrichments" ("tenant_id", "person_id", "provider", "status", "data", "filled", "requested_by")
    values (v_tenant, record_enrichment.subject_id, record_enrichment.provider, v_status, v_data, v_filled, auth.uid())
    on conflict on constraint enrichments_person_provider_key do update set
      "status" = excluded."status",
      "data" = excluded."data",
      "filled" = excluded."filled",
      "fetched_at" = now(),
      "requested_by" = excluded."requested_by"
    returning * into v_row;
  end if;
  if v_company."id" is not null then
    perform "better_supabase".emit_event('company.enriched', jsonb_build_object('organizationId', v_tenant, 'subjectType', record_enrichment.subject_type, 'subjectId', record_enrichment.subject_id, 'provider', record_enrichment.provider, 'status', v_status, 'filled', to_jsonb(v_filled)), 'enrichments/' || v_row."id"::text, (v_tenant::text)::text, null, 'better-supabase/enrichment');
  else
    perform "better_supabase".emit_event('person.enriched', jsonb_build_object('organizationId', v_tenant, 'subjectType', record_enrichment.subject_type, 'subjectId', record_enrichment.subject_id, 'provider', record_enrichment.provider, 'status', v_status, 'filled', to_jsonb(v_filled)), 'enrichments/' || v_row."id"::text, (v_tenant::text)::text, null, 'better-supabase/enrichment');
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', case when v_row."company_id" is not null then 'company' else 'person' end, 'subjectId', coalesce(v_row."company_id", v_row."person_id"), 'provider', v_row."provider", 'status', v_row."status", 'data', v_row."data", 'filled', to_jsonb(v_row."filled"), 'fetchedAt', v_row."fetched_at", 'requestedBy', v_row."requested_by");
end;
$$;

revoke execute
  on function "better_supabase"."record_enrichment"(text, uuid, text, jsonb, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."record_enrichment"(text, uuid, text, jsonb, boolean)
  to authenticated, service_role;

-- A company's or person's stored results, one per provider, newest first.
create or replace function "better_supabase"."enrichments_of" (
  subject_type text,
  subject_id   uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', case when x."company_id" is not null then 'company' else 'person' end, 'subjectId', coalesce(x."company_id", x."person_id"), 'provider', x."provider", 'status', x."status", 'data', x."data", 'filled', to_jsonb(x."filled"), 'fetchedAt', x."fetched_at", 'requestedBy', x."requested_by") order by x."fetched_at" desc, x."provider"), '[]'::jsonb)
  from "better_supabase"."enrichments" x
  where case
      when enrichments_of.subject_type = 'company' then x."company_id" = enrichments_of.subject_id
      when enrichments_of.subject_type = 'person' then x."person_id" = enrichments_of.subject_id
      else false
    end
    and coalesce(better_supabase.can('tenant', x."tenant_id", 'enrichment.read'), false)
$$;

revoke execute on function "better_supabase"."enrichments_of"(text, uuid) from public, anon;

grant execute
  on function "better_supabase"."enrichments_of"(text, uuid)
  to authenticated, service_role;

-- The companies and people a provider has no result for, or one older than
-- stale_after, never enriched first, for a cron. A company needs a domain or
-- a website and a person an email to be looked up.
create or replace function "better_supabase"."enrichment_due" (
  provider     text,
  max_count    integer  default null,
  stale_after  interval default null,
  subject_type text     default null
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(z.target order by z.fetched_at nulls first, z.id), '[]'::jsonb)
  from (
    select * from (
      select jsonb_build_object('kind', 'company', 'organizationId', x."tenant_id", 'subjectType', 'company', 'subjectId', x."id", 'name', x."name", 'domain', x."domain", 'website', x."website") as target, y."fetched_at" as fetched_at, x."id" as id
    from "better_supabase"."companies" x
    left join "better_supabase"."enrichments" y on y."company_id" = x."id" and y."provider" = enrichment_due.provider
    where x."archived_at" is null
      and (enrichment_due.subject_type is null or enrichment_due.subject_type = 'company')
      and (x."domain" is not null or x."website" is not null)
      and (y."fetched_at" is null or y."fetched_at" < now() - coalesce(enrichment_due.stale_after, interval '30 days'))
      union all
      select jsonb_build_object('kind', 'person', 'organizationId', x."tenant_id", 'subjectType', 'person', 'subjectId', x."id", 'name', x."name", 'email', x."email", 'phone', x."phone", 'title', x."title", 'companyDomain', (
    select c."domain" from "better_supabase"."company_people" l
    join "better_supabase"."companies" c on c."id" = l."company_id"
    where l."person_id" = x."id" and c."archived_at" is null
    order by l."is_primary" desc, l."created_at"
    limit 1)) as target, y."fetched_at" as fetched_at, x."id" as id
    from "better_supabase"."people" x
    left join "better_supabase"."enrichments" y on y."person_id" = x."id" and y."provider" = enrichment_due.provider
    where x."archived_at" is null
      and (enrichment_due.subject_type is null or enrichment_due.subject_type = 'person')
      and x."email" is not null
      and (y."fetched_at" is null or y."fetched_at" < now() - coalesce(enrichment_due.stale_after, interval '30 days'))
    ) w
    order by w.fetched_at nulls first, w.id
    limit least(greatest(coalesce(enrichment_due.max_count, 25), 1), 500)
  ) z
$$;

revoke execute
  on function "better_supabase"."enrichment_due"(text, integer, interval, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."enrichment_due"(text, integer, interval, text)
  to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."enrichments"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('enrichment.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."enrichments"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."enrichments"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."enrichments"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What enrichment declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_enrichment"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"enrichment","level":4,"operations":{"read":"enrichment.read","run":"enrichment.run"},"tables":[
  {"name":"better_supabase.enrichments","table":"\"better_supabase\".\"enrichments\"","tenant":"tenant_id"}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_enrichment"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_enrichment"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.enrichments deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"enrichment","event_prefix":"enrichment"}');

-- blocks.enrichment.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."enrichment_target" (
  subject_type text,
  subject_id   uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."enrichment_target"($1, $2) $$;

revoke execute on function "api"."enrichment_target"(text, uuid) from public, anon;

grant execute on function "api"."enrichment_target"(text, uuid) to authenticated, service_role;

create or replace function "api"."record_enrichment" (
  subject_type text,
  subject_id   uuid,
  provider     text,
  result       jsonb,
  fill         boolean default true
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_enrichment"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."record_enrichment"(text, uuid, text, jsonb, boolean)
  from public, anon;

grant execute
  on function "api"."record_enrichment"(text, uuid, text, jsonb, boolean)
  to authenticated, service_role;

create or replace function "api"."enrichments_of" (
  subject_type text,
  subject_id   uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."enrichments_of"($1, $2) $$;

revoke execute on function "api"."enrichments_of"(text, uuid) from public, anon;

grant execute on function "api"."enrichments_of"(text, uuid) to authenticated, service_role;

create or replace function "api"."enrichment_due" (
  provider     text,
  max_count    integer  default null,
  stale_after  interval default null,
  subject_type text     default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."enrichment_due"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."enrichment_due"(text, integer, interval, text)
  from public, anon, authenticated;

grant execute on function "api"."enrichment_due"(text, integer, interval, text) to service_role;
