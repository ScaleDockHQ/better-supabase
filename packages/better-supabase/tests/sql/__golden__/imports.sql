-- ==== alone: schema supabase/schemas/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block imports@4 managed
-- @bsb-hash sha256:7713397ef35d2887ee6e41f9ca79f2ab664386c96ad17be01e207ba4726a6788
-- Import runs and the external record map. import_upsert_batch writes items through the targets blocks and the app register, skips equal content, reports rows a user changed since the last import and marks missing keys on full runs. The dry run, parsing and mapping live in TypeScript.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."import_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source" text not null,
  "status" text not null default 'pending',
  "mapping" jsonb not null default '{}'::jsonb,
  "counts" jsonb not null default '{}'::jsonb,
  "errors" jsonb not null default '[]'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."import_runs" add column "dry_run" boolean not null default false;
alter table "better_supabase"."import_runs" add column "diff" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column "full" boolean not null default false;
alter table "better_supabase"."import_runs" add column "input_checksum" text;
alter table "better_supabase"."import_runs" add column "correlation_id" text;
alter table "better_supabase"."import_runs" add column "mapper_version" text;
alter table "better_supabase"."import_runs" add column "scope_aliases" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column "started_at" timestamptz;
alter table "better_supabase"."import_runs" add column "finished_at" timestamptz;
alter table "better_supabase"."import_runs" add column "plan" jsonb;
alter table "better_supabase"."import_runs" add column "outcome" text;
alter table "better_supabase"."import_runs" add column "lease_expires_at" timestamptz;
alter table "better_supabase"."import_runs" add column "heartbeat_at" timestamptz;
alter table "better_supabase"."import_runs" add column "staging_closed_at" timestamptz;
alter table "better_supabase"."import_runs" add constraint "bsb_import_runs_status"
  check ("status" in ('pending', 'running', 'completed', 'failed', 'canceled'));
alter table "better_supabase"."import_runs" enable row level security;
revoke all on "better_supabase"."import_runs" from public, anon, authenticated;
grant select on "better_supabase"."import_runs" to authenticated;
grant all on "better_supabase"."import_runs" to service_role;
create index "import_runs_tenant_idx" on "better_supabase"."import_runs" ("tenant_id");
-- One pending or running run per organization and source.
create unique index "import_runs_active_idx" on "better_supabase"."import_runs" ("tenant_id", "source") where "status" in ('pending', 'running');

create table "better_supabase"."import_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source" text not null,
  "scope" text not null default '',
  "entity" text not null,
  "external_key" text not null,
  "role" text not null default 'primary',
  "subject_type" text not null,
  "subject_id" text not null,
  "content_hash" text not null,
  "first_run_id" uuid not null,
  "last_run_id" uuid not null,
  "subject_imported_updated_at" timestamptz,
  "source_updated_at" timestamptz,
  "owned_hash" text,
  "went_missing_at" timestamptz,
  constraint "import_records_key" unique ("tenant_id", "source", "scope", "entity", "external_key", "role")
);
create index "import_records_subject_idx" on "better_supabase"."import_records" ("tenant_id", "subject_type", "subject_id");
create index "import_records_export_hashes_idx" on "better_supabase"."import_records" ("tenant_id", "source", "role", "entity", "scope", "external_key");
alter table "better_supabase"."import_records" enable row level security;
revoke all on "better_supabase"."import_records" from public, anon, authenticated;
grant select on "better_supabase"."import_records" to authenticated;
grant all on "better_supabase"."import_records" to service_role;
create table "better_supabase".import_refs (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null,
  "key" text not null,
  "payload" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  constraint import_refs_key unique ("tenant_id", "kind", "key")
);
alter table "better_supabase".import_refs enable row level security;
revoke all on "better_supabase".import_refs from public, anon, authenticated;
grant all on "better_supabase".import_refs to service_role;

create table "better_supabase"."import_chunks" (
  "run_id" uuid not null references "better_supabase"."import_runs" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "entity" text not null,
  "chunk" integer not null,
  "items" jsonb,
  "status" text not null default 'pending',
  "result" jsonb,
  "claimed_at" timestamptz,
  "done_at" timestamptz,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "chunk")
);
-- A done chunk keeps its result and drops its items (ADR 1223).
alter table "better_supabase"."import_chunks" alter column "items" drop not null;
alter table "better_supabase"."import_chunks" add constraint "bsb_import_chunks_status"
  check ("status" in ('pending', 'claimed', 'done', 'failed'));
alter table "better_supabase"."import_chunks" enable row level security;
revoke all on "better_supabase"."import_chunks" from public, anon, authenticated;
grant all on "better_supabase"."import_chunks" to service_role;
create index "import_chunks_tenant_idx" on "better_supabase"."import_chunks" ("tenant_id");
create index "import_chunks_open_idx" on "better_supabase"."import_chunks" ("run_id", "entity") where "status" <> 'done';


create table "better_supabase".import_run_issues (
  "id" uuid primary key default gen_random_uuid(),
  "run_id" uuid not null,
  "tenant_id" uuid not null,
  "source" text not null,
  "entity" text not null,
  "key" text not null,
  "kind" text not null,
  "code" text not null,
  "message" text not null,
  "created_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  constraint bsb_import_run_issues_kind check ("kind" in ('conflict', 'error', 'warning'))
);
create index import_run_issues_tenant_idx
  on "better_supabase".import_run_issues ("tenant_id");
create index import_run_issues_open_idx
  on "better_supabase".import_run_issues ("tenant_id", "source", "entity", "key")
  where "resolved_at" is null;
create index import_run_issues_run_idx
  on "better_supabase".import_run_issues ("run_id", "entity", "created_at", "id");
create index import_run_issues_page_idx
  on "better_supabase".import_run_issues ("run_id", "created_at", "id");
alter table "better_supabase".import_run_issues enable row level security;
revoke all on "better_supabase".import_run_issues from public, anon, authenticated;
grant all on "better_supabase".import_run_issues to service_role;

create table "better_supabase"."import_dry_run_keys" (
  "run_id" uuid not null,
  "tenant_id" uuid not null,
  "entity" text not null,
  "scope" text not null default '',
  "external_key" text not null,
  "action" text not null,
  "subject_type" text,
  "subject_id" text,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "scope", "external_key"),
  constraint bsb_import_dry_run_keys_action check ("action" in ('create', 'update', 'unchanged', 'conflict', 'error'))
);
create index import_dry_run_keys_tenant_idx on "better_supabase"."import_dry_run_keys" ("tenant_id");
alter table "better_supabase"."import_dry_run_keys" enable row level security;
revoke all on "better_supabase"."import_dry_run_keys" from public, anon, authenticated;
grant all on "better_supabase"."import_dry_run_keys" to service_role;

create or replace function "better_supabase"."start_import_run"(tenant uuid, source text, options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_options jsonb := coalesce(start_import_run.options, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', start_import_run.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if start_import_run.source is null or start_import_run.source = '' then
    raise exception 'an import run needs a source' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if jsonb_typeof(coalesce(v_options -> 'scopeAliases', '[]'::jsonb)) <> 'array' then
    raise exception 'scopeAliases must be an array of { scope, of, entities }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    insert into "better_supabase"."import_runs" as r ("tenant_id", "source", "mapping", "dry_run", "full", "input_checksum", "correlation_id", "mapper_version", "scope_aliases", "plan", "lease_expires_at", "created_by")
    values (
      start_import_run.tenant,
      start_import_run.source,
      coalesce(v_options -> 'mapping', '{}'::jsonb),
      coalesce((v_options ->> 'dryRun')::boolean, false),
      coalesce((v_options ->> 'full')::boolean, false),
      v_options ->> 'inputChecksum',
      v_options ->> 'correlationId',
      nullif(v_options ->> 'mapperVersion', ''),
      coalesce(v_options -> 'scopeAliases', '[]'::jsonb),
      v_options -> 'plan',
      now() + interval '30 seconds',
      auth.uid()
    )
    returning r."id" into v_id;
  exception when unique_violation then
    raise exception 'an import of this source is already pending or running' using errcode = '55P03', hint = 'IMPORT_RUN_ACTIVE';
  end;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) to authenticated, service_role;

-- The first release's entry point: a run without options.
create or replace function "better_supabase"."start_import"(tenant uuid, source text, mapping jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select "better_supabase"."start_import_run"(start_import.tenant, start_import.source, jsonb_build_object('mapping', coalesce(start_import.mapping, '{}'::jsonb)));
$$;
revoke execute on function "better_supabase"."start_import"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import"(uuid, text, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."get_import_run"(id uuid, include_details boolean default true)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = get_import_run.id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to read this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if coalesce(get_import_run.include_details, true) then
    return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', v_run."errors", 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
  end if;
  return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', '[]'::jsonb, 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', 0
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_import_run"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."get_import_run"(uuid, boolean) to authenticated, service_role;

-- Newest first. filters is { source, status (each a value or a list), sort,
-- direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749).
create or replace function "better_supabase"."list_import_runs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_import_runs.filters, '{}'::jsonb);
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
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('source', 'status') then
      raise exception 'facet is one of source, status' using errcode = '22023', hint = 'IMPORT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'source' then (r."source")::text when 'status' then (r."status")::text end) as v
      from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
      select 1 from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
revoke execute on function "better_supabase"."list_import_runs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_import_runs"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."cancel_import_run"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = cancel_import_run.id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to cancel this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'this import already finished' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "status" = 'canceled', "finished_at" = now()
  where r."id" = cancel_import_run.id;

  if v_run."dry_run" then
    delete from "better_supabase"."import_chunks" x where x."run_id" = cancel_import_run.id;
    delete from "better_supabase".import_run_issues i where i."run_id" = cancel_import_run.id;
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = cancel_import_run.id;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."cancel_import_run"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_import_run"(uuid) to authenticated, service_role;

-- The run moves from pending to running before the first batch, so a run
-- that dies mid-way is visible as running rather than pending.
create or replace function "better_supabase"."mark_import_running"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_runs" set "status" = 'running', "started_at" = now()
  where "id" = mark_import_running.id and "status" = 'pending';
  if not found then
    raise exception 'no pending import with this id' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."mark_import_running"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_import_running"(uuid) to service_role;

-- Closes a run whose rows the caller wrote itself (`defineImport` without a
-- target); `finish_import_run` closes a run that used `import_upsert_batch`.
create or replace function "better_supabase"."finish_import"(id uuid, status text, count integer, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_source text;
begin
  update "better_supabase"."import_runs" set "status" = finish_import.status,
    "finished_at" = now(),
    "counts" = case when finish_import.status = 'completed' then jsonb_build_object("source", jsonb_build_object('inserted', finish_import.count, 'updated', 0, 'unchanged', 0, 'conflicted', 0, 'missing', 0)) else "counts" end,
    "errors" = case when finish_import.error is null then "errors" else "errors" || jsonb_build_array(jsonb_build_object('entity', "source", 'key', null, 'code', 'IMPORT_ITEM_INVALID', 'message', finish_import.error)) end
  where "id" = finish_import.id
  returning "tenant_id", "source" into v_tenant, v_source;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if finish_import.status = 'failed' then
    null;
  else
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."finish_import"(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import"(uuid, text, integer, text) to service_role;

create or replace function "better_supabase"."import_note_issue"(run uuid, entity text, key text, kind text, code text, message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_note_issue.run;
  if v_tenant is null or import_note_issue.key is null or import_note_issue.key = '' then
    return;
  end if;
  insert into "better_supabase".import_run_issues ("run_id", "tenant_id", "source", "entity", "key", "kind", "code", "message")
  values (import_note_issue.run, v_tenant, v_source, import_note_issue.entity, import_note_issue.key, import_note_issue.kind, import_note_issue.code, import_note_issue.message);
end;
$$;

create or replace function "better_supabase"."import_note_warnings"(run uuid, entity text, warnings jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_warning jsonb;
begin
  if jsonb_typeof(import_note_warnings.warnings) is distinct from 'array' then
    return;
  end if;
  for v_warning in select value from jsonb_array_elements(import_note_warnings.warnings) loop
    perform "better_supabase"."import_note_issue"(
      import_note_warnings.run,
      import_note_warnings.entity,
      coalesce(v_warning ->> 'key', ''),
      'warning',
      coalesce(v_warning ->> 'code', 'IMPORT_WARNING'),
      coalesce(v_warning ->> 'message', '')
    );
  end loop;
end;
$$;
revoke execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) from public, anon, authenticated;
-- process_import_dry_run (security invoker, service role) re-records a dry
-- run's issues after its rollback.
grant execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) to service_role;
grant execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) to service_role;

create or replace function "better_supabase"."import_clear_issues"(run uuid, entity text, key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_clear_issues.run;
  if v_tenant is null then
    return;
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = v_tenant and i."source" = v_source
    and i."entity" = import_clear_issues.entity and i."key" = import_clear_issues.key
    and i."resolved_at" is null;
end;
$$;
revoke execute on function "better_supabase"."import_clear_issues"(uuid, text, text) from public, anon, authenticated;

-- Pages the issues of one run by keyset on (created_at, id): pass the previous page's next_cursor as
-- after; there is no offset (ADR 1357). The total counts at most 10,000 rows and is null on a
-- keyset page, so a caller keeps the one it read on the first page.

create or replace function "better_supabase"."list_import_issues"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_issues.row_limit, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_total integer;
  v_rows jsonb;
  v_next text;
  v_found integer;
begin
  select r."tenant_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_issues.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import issues' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_issues.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  else
    select count(*) into v_total from (
      select 1 from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
      limit 10001
    ) c;
  end if;
  select coalesce(jsonb_agg(to_jsonb(t) - 'id' - 'n' order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."kind", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object(
    'rows', v_rows,
    'total', case when v_total is null then null else least(v_total, 10000) end,
    'capped', coalesce(v_total > 10000, false),
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) to authenticated, service_role;

-- Every conflict of one run, paged by keyset on (created_at, id), where a batch's
-- conflictKeys stops at 100. Pass the previous page's next_cursor as after.
create or replace function "better_supabase"."list_import_conflicts"(run uuid, entity text default null, after text default null, row_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_conflicts.row_limit, 100), 1), 1000);
  v_after_at timestamptz;
  v_after_id uuid;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_conflicts.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import conflicts' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_conflicts.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('entity', t."entity", 'key', t."key", 'code', t."code", 'message', t."message", 'createdAt', t."created_at", 'resolvedAt', t."resolved_at") order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_conflicts.run and i."kind" = 'conflict'
        and (list_import_conflicts.entity is null or i."entity" = list_import_conflicts.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object('rows', v_rows, 'next_cursor', case when v_found > v_limit then v_next else null end);
end;
$$;
revoke execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) to authenticated, service_role;

-- Counts and the changed fields of a dry run, paged by position in the diff: pass the previous
-- page's next_cursor as after; there is no offset (ADR 1357).

create or replace function "better_supabase"."list_import_diff"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_counts jsonb;
  v_diff jsonb;
  v_limit integer := least(greatest(coalesce(list_import_diff.row_limit, 50), 1), 200);
  v_after integer := 0;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id", r."counts", r."diff" into v_tenant, v_counts, v_diff from "better_supabase"."import_runs" r where r."id" = list_import_diff.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list the import diff' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_diff.after is not null then
    if list_import_diff.after !~ '^[0-9]{1,9}$' then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_after := list_import_diff.after::integer;
  end if;
  select coalesce(jsonb_agg(d.value order by d.ord) filter (where d.n <= v_limit), '[]'::jsonb),
    count(*),
    max(d.ord::text) filter (where d.n = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.value, p.ord, row_number() over (order by p.ord) as n
    from (
      select e.value, e.ord
      from jsonb_array_elements(coalesce(v_diff, '[]'::jsonb)) with ordinality e(value, ord)
      where e.ord > v_after
        and (list_import_diff.entity is null or e.value ->> 'entity' = list_import_diff.entity)
      order by e.ord
      limit v_limit + 1
    ) p
  ) d;
  return jsonb_build_object(
    'counts', case when list_import_diff.entity is null then v_counts else coalesce(v_counts -> list_import_diff.entity, '{}'::jsonb) end,
    'rows', v_rows,
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) to authenticated, service_role;

create or replace function "better_supabase"."resolve_import_conflict"(tenant uuid, source text, entity text, key text, action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_import_conflict.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to resolve an import conflict' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if resolve_import_conflict.action = 'keep' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = now()
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  elsif resolve_import_conflict.action = 'overwrite' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = null, "owned_hash" = null
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  else
    raise exception 'action must be keep or overwrite' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = resolve_import_conflict.tenant
    and i."source" = resolve_import_conflict.source
    and i."entity" = resolve_import_conflict.entity
    and i."key" = resolve_import_conflict.key
    and i."kind" = 'conflict'
    and i."resolved_at" is null;
  get diagnostics v_resolved = row_count;
  return jsonb_build_object('action', resolve_import_conflict.action, 'resolved', v_resolved);
end;
$$;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to service_role;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."import_integrity"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_checks jsonb := '[]'::jsonb;
  v_name text;
  v_severity text;
  v_count integer;
  v_ids jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', import_integrity.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to check this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  for v_name, v_severity, v_count, v_ids in
    select 'duplicate_keys', 'error', count(*)::integer, coalesce(jsonb_agg(sample), '[]'::jsonb) from (
      select min(d."id"::text) as sample from "better_supabase"."import_records" d
      where d."tenant_id" = import_integrity.tenant
        and (import_integrity.source is null or d."source" = import_integrity.source)
      group by d."entity", d."external_key"
      having count(distinct d."subject_id") > 1
    ) q
  loop
    v_checks := v_checks || jsonb_build_array(jsonb_build_object(
      'name', v_name, 'severity', v_severity, 'count', v_count, 'ids', coalesce(v_ids, '[]'::jsonb)));
  end loop;
  return jsonb_build_object('checks', v_checks);
end;
$$;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to service_role;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to authenticated, service_role;

create table "better_supabase".import_sources (
  "id" text primary key,
  "label_key" text not null,
  "description_key" text not null,
  "file_types" text[] not null default '{}',
  "entities" text[] not null default '{}',
  "docs_link" text
);
alter table "better_supabase".import_sources enable row level security;
revoke all on "better_supabase".import_sources from public, anon, authenticated;
grant all on "better_supabase".import_sources to service_role;

create or replace function "better_supabase"."register_import_source"(id text, label_key text, description_key text, file_types text[], entities text[], docs_link text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'not allowed to register an import source' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  insert into "better_supabase".import_sources ("id", "label_key", "description_key", "file_types", "entities", "docs_link")
  values (register_import_source.id, register_import_source.label_key, register_import_source.description_key,
    coalesce(register_import_source.file_types, '{}'), coalesce(register_import_source.entities, '{}'), register_import_source.docs_link)
  on conflict ("id") do update set
    "label_key" = excluded."label_key",
    "description_key" = excluded."description_key",
    "file_types" = excluded."file_types",
    "entities" = excluded."entities",
    "docs_link" = excluded."docs_link";
end;
$$;
revoke execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) from public, anon, authenticated;
grant execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) to service_role;

create or replace function "better_supabase"."list_import_sources"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s."id", 'labelKey', s."label_key", 'descriptionKey', s."description_key",
    'fileTypes', s."file_types", 'entities', s."entities", 'docsLink', s."docs_link"
  ) order by s."id"), '[]'::jsonb)
  from "better_supabase".import_sources s
$$;
revoke execute on function "better_supabase"."list_import_sources"() from public, anon;
grant execute on function "better_supabase"."list_import_sources"() to authenticated, service_role;

-- Every run of the tenant, whoever started it: the CLI, an API or the UI.
-- Needs the permission that lists the tenant's runs.
create or replace function "better_supabase"."list_import_source_runs"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_source_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', r."id", 'source', r."source", 'status', r."status", 'createdAt', r."created_at"
    ) order by r."created_at" desc), '[]'::jsonb)
    from "better_supabase"."import_runs" r
    where r."tenant_id" = list_import_source_runs.tenant
      and (list_import_source_runs.source is null or r."source" = list_import_source_runs.source)
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_source_runs"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_import_source_runs"(uuid, text) to authenticated, service_role;


-- Writes the items of one entity: an unknown key inserts, an equal hash is
-- unchanged and writes nothing, a changed hash updates unless the row changed
-- after the last import (conflicted). Returns the counts and the item errors.
create or replace function "better_supabase"."import_apply_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_apply_batch.run;
  v_entity text := import_apply_batch.entity;
  v_items jsonb := import_apply_batch.items;
  v_run "better_supabase"."import_runs";
  v_item jsonb;
  v_call jsonb;
  v_key text;
  v_scope text;
  v_data jsonb;
  v_hash text;
  v_source_at timestamptz;
  v_diff jsonb := '[]'::jsonb;
  v_rec "better_supabase"."import_records";
  v_other text;
  v_found boolean;
  v_done boolean;
  v_subject_id text;
  v_subject_type text;
  v_current timestamptz;
  v_owned text;
  v_natural text;
  v_ref_map jsonb := '{}'::jsonb;
  v_resolved jsonb := '{}'::jsonb;
  v_out jsonb;
  v_subjects jsonb;
  v_subject jsonb;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
  v_conflicted integer := 0;
  v_conflict_keys jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_issue text;
  v_message text;
  v_hint text;
  v_isolate boolean := false;
  v_clear_keys text[] := '{}';
  v_known jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_slot text;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if v_entity <> all (array[]::text[]) then
    raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
  end if;
  if jsonb_typeof(v_items) <> 'array' then
    raise exception 'items must be an array of { key, scope, data, refs }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  v_ref_map := '{}'::jsonb;
  v_known := coalesce((
    select jsonb_object_agg(k."scope" || chr(31) || k."external_key", to_jsonb(k))
    from "better_supabase"."import_records" k
    where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
      and k."entity" = v_entity and k."role" = 'primary'
      and (k."scope", k."external_key") in (
        select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(v_items) e
      )
  ), '{}'::jsonb);

  -- Happy path runs the whole batch inside one subtransaction to avoid
  -- exceeding Postgres's 64-entry subtransaction cache; any failure rolls
  -- back and replays row-by-row with per-item isolation.
  loop
    v_diff := '[]'::jsonb;
    v_inserted := 0;
    v_updated := 0;
    v_unchanged := 0;
    v_conflicted := 0;
    v_conflict_keys := '[]'::jsonb;
    v_errors := '[]'::jsonb;
    v_warnings := '[]'::jsonb;
    v_clear_keys := '{}';
    v_seen := '{}'::jsonb;
    begin
      for v_item in
        select e.value from jsonb_array_elements(v_items) e
        order by e.value #>> '{data,orderBy}', e.value #>> '{data,readAt}', e.value ->> 'key'
      loop
        v_issue := null;
        v_key := v_item ->> 'key';
        v_scope := coalesce(v_item ->> 'scope', '');
        v_data := v_item -> 'data';

        if v_key is null or v_key = '' or jsonb_typeof(v_data) is distinct from 'object' then
          v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', 'IMPORT_ITEM_INVALID', 'message', 'an item needs a key and a data object'));
          perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', 'IMPORT_ITEM_INVALID', 'an item needs a key and a data object');
          continue;
        end if;

        

        if not v_isolate then
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
        else
          begin
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
          exception when others then
            get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
            v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
            perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), v_message);
          end;
        end if;
      end loop;

      

      if cardinality(v_clear_keys) > 0 then
        update "better_supabase".import_run_issues i
        set "resolved_at" = now()
        where i."tenant_id" = v_run."tenant_id"
          and i."source" = v_run."source"
          and i."entity" = v_entity
          and i."key" = any (v_clear_keys)
          and i."resolved_at" is null;
      end if;

      exit;
    exception when others then
      if v_isolate then
        raise;
      end if;
      v_isolate := true;
    end;
  end loop;

  perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_warnings);

  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'unchanged', v_unchanged, 'conflicted', v_conflicted, 'errors', v_errors) || case when jsonb_array_length(v_conflict_keys) > 0 then jsonb_build_object('conflictKeys', v_conflict_keys) else '{}'::jsonb end || case when jsonb_array_length(v_diff) > 0 then jsonb_build_object('diff', v_diff) else '{}'::jsonb end || case when jsonb_array_length(v_warnings) > 0 then jsonb_build_object('warnings', v_warnings) else '{}'::jsonb end;
end;
$$;
revoke execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) to service_role;

-- Turns import mode on for the rest of the transaction (ADR 0141): the outbox
-- applies the imports.events policy, the audit log tags entries as
-- integration with the correlation id import:<run> (imports.audit decides rows
-- or one summary per entity) and ctx.importing() guards skip their side
-- effects. The setting is transaction-local and better_supabase.import_run()
-- only reports it to the service role, so no user session can turn it on.
create or replace function "better_supabase"."begin_import_session"(run uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can begin an import session' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  select r."status"::text into v_status from "better_supabase"."import_runs" r where r."id" = begin_import_session.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_status <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  perform set_config('better_supabase.import_run', begin_import_session.run::text, true);
  perform set_config('better_supabase.correlation_id', 'import:' || begin_import_session.run::text, true);
  perform set_config('better_supabase.import_events', '{}', true);
  perform set_config('better_supabase.import_audit', 'rows', true);
  return begin_import_session.run;
end;
$$;
revoke execute on function "better_supabase"."begin_import_session"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."begin_import_session"(uuid) to service_role;

-- The single write path of an import (service role). It begins the import
-- session for its writes and restores the caller's settings afterwards. A dry
-- run writes inside a subtransaction it rolls back, then keeps the counts.
create or replace function "better_supabase"."import_upsert_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_upsert_batch.run;
  v_entity text := import_upsert_batch.entity;
  v_run "better_supabase"."import_runs";
  v_result jsonb;
  v_row jsonb;
  v_name text;
  v_previous jsonb := '{}'::jsonb;
  v_before jsonb;
  v_keys jsonb := '[]'::jsonb;
  -- process_import_dry_run holds every batch of a dry run in one transaction
  -- and records the keys, issues and counts itself after its rollback.
  v_hold boolean := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '') = import_upsert_batch.run::text;
begin
  -- No row lock here: two batches of one run write at the same time, and the
  -- counts update at the end is the only statement that locks the run row.
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  v_hold := v_hold and v_run."dry_run";
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? v_entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = v_run_id
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    raise exception 'an earlier import wave still has open chunks' using errcode = '55000', hint = 'IMPORT_DEPENDENCY_OPEN';
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    v_previous := v_previous || jsonb_build_object(v_name, coalesce(current_setting(v_name, true), ''));
  end loop;
  perform "better_supabase"."begin_import_session"(v_run_id);

  if v_hold then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
    v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
    v_result := v_result || jsonb_build_object('keys', v_keys);
  elsif v_run."dry_run" then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    begin
      v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
      v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
      raise exception 'dry run' using errcode = 'BSDRY';
    exception when sqlstate 'BSDRY' then
      null;
    end;
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);
  else
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
  end if;
  if not v_hold then

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    perform set_config(v_name, v_previous ->> v_name, true);
  end loop;

  if not v_hold then
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
  end if;
  return v_result || jsonb_build_object('dryRun', v_run."dry_run");
end;
$$;
revoke execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) to service_role;

-- Bulk external key to subject. keys is an array of text, or of { key, scope,
-- role }; a scope that aliases another resolves through it.
create or replace function "better_supabase"."import_resolve"(run uuid, entity text, keys jsonb)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = import_resolve.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if jsonb_typeof(import_resolve.keys) <> 'array' then
    raise exception 'keys must be an array' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('key', q.key, 'scope', q.scope, 'role', q.role, 'subjectType', m."subject_type", 'subjectId', m."subject_id") order by q.ord)
    from (
      select k.ord,
        case when jsonb_typeof(k.value) = 'string' then k.value #>> '{}' else k.value ->> 'key' end as key,
        case when jsonb_typeof(k.value) = 'string' then '' else coalesce(k.value ->> 'scope', '') end as scope,
        case when jsonb_typeof(k.value) = 'string' then 'primary' else coalesce(k.value ->> 'role', 'primary') end as role
      from jsonb_array_elements(import_resolve.keys) with ordinality k(value, ord)
    ) q
    join lateral (
      select d."subject_type" as "subject_type", d."subject_id" as "subject_id", 0 as preference
      from "better_supabase"."import_dry_run_keys" d
      where v_run."dry_run" and d."run_id" = import_resolve.run and d."entity" = import_resolve.entity
        and d."external_key" = q.key and d."scope" = q.scope and q.role = 'primary'
        and d."action" <> 'error' and d."subject_id" is not null
      union all
      (select x."subject_type", x."subject_id", 1
      from "better_supabase"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source"
        and x."entity" = import_resolve.entity and x."external_key" = q.key and x."role" = q.role
        and (x."scope" = q.scope or x."scope" in (
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = q.scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? import_resolve.entity)
        ))
      order by (x."scope" = q.scope) desc
      limit 1)
      order by 3
      limit 1
    ) m on true
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) to service_role;

-- Closes a run that wrote through import_upsert_batch. A full run marks the
-- records of its entities it didn't see, and never deletes them.
create or replace function "better_supabase"."finish_import_run"(run uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := finish_import_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_missing integer;
  v_total integer := 0;
  v_counts jsonb;
  v_outcome text := 'completed';
  v_expected integer;
  v_applied integer;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if exists (select 1 from "better_supabase"."import_chunks" c where c."run_id" = v_run_id and c."status" <> 'done') then
    raise exception 'the import has chunks that are not done' using errcode = 'PT409', hint = 'IMPORT_CHUNKS_OPEN';
  end if;
  v_counts := v_run."counts";

  if v_run."full" then
    for v_entity in select k.key from jsonb_object_keys(v_run."counts") k(key) loop
      select count(*)::integer into v_missing from "better_supabase"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
        and x."role" = 'primary' and x."last_run_id" <> v_run_id
        and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      if not v_run."dry_run" then
        update "better_supabase"."import_records" x set "went_missing_at" = coalesce(x."went_missing_at", now())
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
          and x."last_run_id" <> v_run_id
          and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      end if;
      v_counts := jsonb_set(v_counts, array[v_entity, 'missing'], to_jsonb(v_missing));
    end loop;
  end if;

  if v_run."plan" is not null and jsonb_typeof(v_run."plan") = 'object' then
    -- The plan's entity counts; waves and unordered are its other keys.
    for v_entity in select k.key from jsonb_each(v_run."plan") k where jsonb_typeof(k.value) = 'number' loop
      v_expected := coalesce((v_run."plan" ->> v_entity)::integer, 0);
      v_applied := coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'unchanged')::integer, 0);
      if v_applied < v_expected then
        v_outcome := 'incomplete';
        v_counts := jsonb_set(coalesce(v_counts, '{}'::jsonb), array[v_entity, 'missing'], to_jsonb(v_expected - v_applied), true);
      end if;
    end loop;
  end if;
  if v_outcome = 'completed' and (
    jsonb_array_length(coalesce(v_run."errors", '[]'::jsonb)) > 0
    or exists (
      select 1 from jsonb_each(coalesce(v_counts, '{}'::jsonb)) v_entity_counts(key, value)
      where coalesce((v_entity_counts.value ->> 'conflicted')::integer, 0) > 0
    )
  ) then
    v_outcome := 'completed_with_issues';
  end if;

  update "better_supabase"."import_runs" r set "status" = 'completed', "outcome" = v_outcome, "finished_at" = now(), "counts" = v_counts
  where r."id" = v_run_id;

  if not v_run."dry_run" then
    for v_entity in select k.key from jsonb_object_keys(v_counts) k(key) loop
      v_total := v_total + coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0) + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0);
      null;
    end loop;
    null;
  else
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = v_run_id;
  end if;
  return v_counts;
end;
$$;
revoke execute on function "better_supabase"."finish_import_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import_run"(uuid) to service_role;

create or replace function "better_supabase"."heartbeat_import_run"(run uuid, seconds integer default 30)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_until timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can heartbeat an import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_runs" r set "heartbeat_at" = now(), "lease_expires_at" = now() + make_interval(secs => greatest(heartbeat_import_run.seconds, 1))
  where r."id" = heartbeat_import_run.run and r."status" = 'running'
  returning r."lease_expires_at" into v_until;
  if v_until is null then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  return v_until;
end;
$$;
revoke execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) to service_role;

create or replace function "better_supabase"."import_ensure_ref"(tenant uuid, kind text, key text, defaults jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_created boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can ensure an import ref' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if import_ensure_ref.kind is null or import_ensure_ref.key is null or import_ensure_ref.key = '' then
    raise exception 'a ref needs a kind and a key' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select r."id" into v_id from "better_supabase".import_refs r
  where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
  if v_id is null then
    insert into "better_supabase".import_refs ("tenant_id", "kind", "key", "payload")
    values (import_ensure_ref.tenant, import_ensure_ref.kind, import_ensure_ref.key, coalesce(import_ensure_ref.defaults, '{}'::jsonb))
    on conflict ("tenant_id", "kind", "key") do nothing
    returning "id" into v_id;
    v_created := v_id is not null;
    if v_id is null then
      select r."id" into v_id from "better_supabase".import_refs r
      where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
    end if;
  end if;
  return jsonb_build_object(
    'id', v_id,
    'created', v_created,
    'warnings', case when v_created then jsonb_build_array(jsonb_build_object('code', 'IMPORT_REF_CREATED', 'kind', import_ensure_ref.kind, 'key', import_ensure_ref.key)) else '[]'::jsonb end
  );
end;
$$;
revoke execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) to service_role;

create or replace function "better_supabase"."import_entities"()
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select array[]::text[] $$;
revoke execute on function "better_supabase"."import_entities"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_entities"() to service_role;


create or replace function "better_supabase"."rebase_import_records"(tenant uuid, source text, entities text[] default null, keys text[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can rebase import records' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_records" x
  set "subject_imported_updated_at" = coalesce((null), x."subject_imported_updated_at"),
      "owned_hash" = coalesce((null), x."owned_hash")
  where x."tenant_id" = rebase_import_records.tenant
    and x."source" = rebase_import_records.source
    and (rebase_import_records.entities is null or x."entity" = any (rebase_import_records.entities))
    and (rebase_import_records.keys is null or x."external_key" = any (rebase_import_records.keys));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) to service_role;


-- Queues one job per chunk of an entity's items, so a worker writes a large
-- import in batches; the dedupe key makes a retry harmless.
create or replace function "better_supabase"."enqueue_import_chunks"(run uuid, entity text, chunks integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_chunk integer;
  v_failed integer[];
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = enqueue_import_chunks.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if enqueue_import_chunks.chunks is null or enqueue_import_chunks.chunks < 1 then
    raise exception 'chunks must be at least 1' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select coalesce(array_agg(x."chunk"), '{}') into v_failed from "better_supabase"."import_chunks" x
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed';
  -- A failed chunk that still has its items goes back to pending, with a new
  -- job, so a retry reaches it.
  update "better_supabase"."import_chunks" x set "status" = 'pending', "claimed_at" = null,
    "done_at" = null, "result" = null
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed' and x."items" is not null;
  for v_chunk in 0 .. enqueue_import_chunks.chunks - 1 loop
    if v_chunk = any (v_failed) then
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text || ':retry:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    else
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text, dedupe_running => false);
    end if;
  end loop;
  return enqueue_import_chunks.chunks;
end;
$$;
revoke execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) to service_role;

-- Stores the items of one chunk of an entity, ready for a worker. Storing a chunk
-- again before it is done replaces its items; a done chunk is left as it is and
-- the answer is false.
create or replace function "better_supabase"."store_import_chunk"(run uuid, entity text, chunk integer, items jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = store_import_chunk.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."staging_closed_at" is not null then
    raise exception 'the import''s staging is closed; no more chunks are taken' using errcode = 'PT409', hint = 'IMPORT_STAGING_CLOSED';
  end if;
  if store_import_chunk.chunk is null or store_import_chunk.chunk < 0 or jsonb_typeof(store_import_chunk.items) is distinct from 'array' then
    raise exception 'a chunk has a number from 0 and an array of items' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  insert into "better_supabase"."import_chunks" ("run_id", "tenant_id", "entity", "chunk", "items")
  values (store_import_chunk.run, v_run."tenant_id", store_import_chunk.entity, store_import_chunk.chunk, store_import_chunk.items)
  on conflict ("run_id", "entity", "chunk") do update
    set "items" = excluded."items", "status" = 'pending', "claimed_at" = null, "result" = null, "done_at" = null
    where "better_supabase"."import_chunks"."status" <> 'done';
  return found;
end;
$$;
revoke execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- Marks a chunk failed with the message a worker gives, so a run can report it
-- instead of retrying it forever. Storing the chunk again makes it pending. A done
-- chunk stays done and the answer is false. A final failure (the queue's last
-- attempt) also fails the run with the chunk's message.

create or replace function "better_supabase"."fail_import_chunk"(run uuid, entity text, chunk integer, message text, final boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_message text := left(coalesce(fail_import_chunk.message, ''), 500);
begin
  update "better_supabase"."import_chunks" x set "status" = 'failed', "done_at" = now(),
    "result" = jsonb_build_object('failed', true, 'message', v_message)
  where x."run_id" = fail_import_chunk.run and x."entity" = fail_import_chunk.entity
    and x."chunk" = fail_import_chunk.chunk and x."status" in ('pending', 'claimed', 'failed');
  if not found then
    return false;
  end if;
  if coalesce(fail_import_chunk.final, false) then
    update "better_supabase"."import_runs" r set "status" = 'failed', "outcome" = 'failed', "finished_at" = now(),
      "errors" = r."errors" || jsonb_build_array(jsonb_build_object(
        'entity', fail_import_chunk.entity, 'key', null, 'code', 'IMPORT_CHUNK_FAILED',
        'message', 'chunk ' || fail_import_chunk.chunk::text || ': ' || v_message))
    where r."id" = fail_import_chunk.run and r."status" in ('pending', 'running');
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) to service_role;

-- Takes a pending chunk, or one whose claim is older than lease seconds (a worker
-- that died), and returns { entity, chunk, items }. Null when the chunk is done,
-- missing or held by a live worker. Rows another worker holds are skipped, not waited for.
create or replace function "better_supabase"."claim_import_chunk"(run uuid, entity text, chunk integer, lease integer default 300)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_items jsonb;
begin
  with pick as (
    select x."run_id", x."entity", x."chunk"
    from "better_supabase"."import_chunks" x
    where x."run_id" = claim_import_chunk.run and x."entity" = claim_import_chunk.entity and x."chunk" = claim_import_chunk.chunk
      and x."items" is not null
      and (x."status" = 'pending' or (x."status" = 'claimed' and x."claimed_at" < now() - make_interval(secs => greatest(claim_import_chunk.lease, 1))))
    for update skip locked
  )
  update "better_supabase"."import_chunks" x set "status" = 'claimed', "claimed_at" = now()
  from pick
  where x."run_id" = pick."run_id" and x."entity" = pick."entity" and x."chunk" = pick."chunk"
  returning x."items" into v_items;
  if v_items is null then
    return null;
  end if;
  return jsonb_build_object('entity', claim_import_chunk.entity, 'chunk', claim_import_chunk.chunk, 'items', v_items);
end;
$$;
revoke execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) to service_role;

-- Marks a claimed chunk done and keeps what its batch answered. Its items are
-- written, so they are dropped.
create or replace function "better_supabase"."complete_import_chunk"(run uuid, entity text, chunk integer, result jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = complete_import_chunk.result, "items" = null
  where x."run_id" = complete_import_chunk.run and x."entity" = complete_import_chunk.entity
    and x."chunk" = complete_import_chunk.chunk and x."status" = 'claimed';
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- One worker step: claim the chunk, write it with import_upsert_batch and mark it
-- done, in one transaction, so a failure leaves the chunk pending for the next try.
-- A chunk that is done answers what its batch answered; one that is missing or
-- held by another worker, or of a run that is not running, answers { skipped: true };
-- one marked failed answers { failed: true, message }. A chunk whose earlier wave
-- is still open is queued again with a delay and answers { waiting: true }.
create or replace function "better_supabase"."process_import_chunk"(run uuid, entity text, chunk integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_done jsonb;
  v_claim jsonb;
  v_result jsonb;
begin
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'done';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('done', true);
  end if;
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'failed';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('failed', true);
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = process_import_chunk.run;
  if not found or v_run."status" <> 'running' then
    return jsonb_build_object('skipped', true);
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? process_import_chunk.entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = process_import_chunk.run
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', process_import_chunk.run, 'entity', process_import_chunk.entity, 'chunk', process_import_chunk.chunk), delay => 10, dedupe_key => process_import_chunk.run::text || ':' || process_import_chunk.entity || ':' || process_import_chunk.chunk::text || ':wait:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    return jsonb_build_object('waiting', true);
  end if;
  v_claim := "better_supabase"."claim_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk);
  if v_claim is null then
    return jsonb_build_object('skipped', true);
  end if;
  v_result := "better_supabase"."import_upsert_batch"(process_import_chunk.run, process_import_chunk.entity, v_claim -> 'items');
  perform "better_supabase"."complete_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk, v_result);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) to service_role;

-- How many chunks of a run are pending, claimed and done, so a caller knows when to
-- finish the run.
create or replace function "better_supabase"."import_chunk_progress"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'pending', count(*) filter (where x."status" = 'pending'),
    'claimed', count(*) filter (where x."status" = 'claimed'),
    'done', count(*) filter (where x."status" = 'done'),
    'failed', count(*) filter (where x."status" = 'failed'),
    'stagingClosed', exists (
      select 1 from "better_supabase"."import_runs" r
      where r."id" = import_chunk_progress.run and r."staging_closed_at" is not null)
  )
  from "better_supabase"."import_chunks" x
  where x."run_id" = import_chunk_progress.run
$$;
revoke execute on function "better_supabase"."import_chunk_progress"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_progress"(uuid) to service_role;

-- Marks that every chunk of a run is stored: store_import_chunk refuses new
-- ones with IMPORT_STAGING_CLOSED, and with chunks.requireClosedStaging
-- finish_import_run waits for it. Closing again keeps the first time; a run
-- that is not pending or running answers IMPORT_RUN_NOT_RUNNING.
create or replace function "better_supabase"."close_import_staging"(run uuid)
returns timestamptz
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = close_import_staging.run for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "staging_closed_at" = coalesce(r."staging_closed_at", now())
  where r."id" = close_import_staging.run
  returning r."staging_closed_at" into v_run."staging_closed_at";
  return v_run."staging_closed_at";
end;
$$;
revoke execute on function "better_supabase"."close_import_staging"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."close_import_staging"(uuid) to service_role;

-- Writes every pending chunk of a dry run in one transaction and rolls it back
-- at the end, so a later entity resolves the rows an earlier one would create
-- (ADR 1294). Store all chunks first; the call is as long as the whole import.
-- It locks the run and its chunks for the whole call, so a second call waits
-- and a queue worker's process_import_chunk skips them; don't also enqueue the
-- chunks of a dry run.
create or replace function "better_supabase"."process_import_dry_run"(run uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := process_import_dry_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_chunk record;
  v_result jsonb;
  v_keys jsonb;
  v_row jsonb;
  v_entry jsonb;
  v_found jsonb := '[]'::jsonb;
  v_message text;
  v_hint text;
  v_processed integer := 0;
  v_failed integer := 0;
  v_previous text := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '');
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not v_run."dry_run" then
    raise exception 'only a dry run writes its chunks in one rolled-back transaction' using errcode = '22023', hint = 'IMPORT_NOT_DRY_RUN';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;

  -- A chunk a worker claimed within the default lease is still being written
  -- in another transaction, so its rows would be missing here.
  if exists (
    select 1 from "better_supabase"."import_chunks" x
    where x."run_id" = v_run_id and x."status" = 'claimed'
      and x."claimed_at" >= now() - interval '300 seconds'
  ) then
    raise exception 'a worker holds a chunk of this dry run; process a dry run with process_import_dry_run only' using errcode = 'PT409', hint = 'IMPORT_DRY_RUN_BUSY';
  end if;
  -- Locked outside the rolled-back block, so the locks outlive its rollback.
  perform 1 from "better_supabase"."import_chunks" x
  where x."run_id" = v_run_id and x."status" in ('pending', 'claimed') and x."items" is not null
  for update;

  perform set_config('better_supabase.import_dry_run_hold', v_run_id::text, true);
  begin
    for v_chunk in
      select x."entity" as entity, x."chunk" as chunk
      from "better_supabase"."import_chunks" x
      left join lateral (
        select w.n from jsonb_array_elements(case when jsonb_typeof(v_run."plan" -> 'waves') = 'array' then v_run."plan" -> 'waves' else '[]'::jsonb end) with ordinality as w(wave, n)
        where w.wave ? x."entity"
        limit 1
      ) wave on true
      left join lateral (
        select min(o."created_at") as first_at from "better_supabase"."import_chunks" o
        where o."run_id" = v_run_id and o."entity" = x."entity"
      ) staged on true
      where x."run_id" = v_run_id and x."status" = 'pending' and x."items" is not null
      order by wave.n nulls last, staged.first_at, x."entity", x."chunk"
    loop
      begin
        v_result := "better_supabase"."process_import_chunk"(v_run_id, v_chunk.entity, v_chunk.chunk);
        v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'result', v_result));
      exception when others then
        get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
        -- A chunk whose earlier wave failed stays pending.
        if v_hint is distinct from 'IMPORT_DEPENDENCY_OPEN' then
          v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'failed', true, 'message', v_message));
        end if;
      end;
    end loop;
    raise exception 'dry run' using errcode = 'BSDRY';
  exception when sqlstate 'BSDRY' then
    null;
  end;
  perform set_config('better_supabase.import_dry_run_hold', v_previous, true);

  for v_entry in select e.value from jsonb_array_elements(v_found) e loop
    v_entity := v_entry ->> 'entity';
    if coalesce((v_entry ->> 'failed')::boolean, false) then
      perform "better_supabase"."fail_import_chunk"(v_run_id, v_entity, (v_entry ->> 'chunk')::integer, v_entry ->> 'message');
      v_failed := v_failed + 1;
      continue;
    end if;
    v_result := v_entry -> 'result';
    if coalesce((v_result ->> 'skipped')::boolean, false) then
      continue;
    end if;
    v_keys := coalesce(v_result -> 'keys', '[]'::jsonb);
    v_result := v_result - 'keys';
    update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = v_result, "items" = null, "claimed_at" = null
    where x."run_id" = v_run_id and x."entity" = v_entity and x."chunk" = (v_entry ->> 'chunk')::integer
      and x."status" in ('pending', 'claimed');
    if not found then
      continue;
    end if;
    
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
    v_processed := v_processed + 1;
  end loop;

  return jsonb_build_object('processed', v_processed, 'failed', v_failed,
    'counts', (select r."counts" from "better_supabase"."import_runs" r where r."id" = v_run_id));
end;
$$;
revoke execute on function "better_supabase"."process_import_dry_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_dry_run"(uuid) to service_role;

-- The imports job of maintenance(): drops the items of chunks whose run ended
-- and of failed chunks older than keepFailedItems.
create or replace function "better_supabase"."import_chunk_maintenance"()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_canceled integer := 0;
  v_failed integer := 0;
  v_cleared integer;
  v_stale "better_supabase"."import_runs";
begin
  update "better_supabase"."import_chunks" x set "items" = null
  where x."items" is not null
    and (x."run_id" in (
        select r."id" from "better_supabase"."import_runs" r
        where r."status" in ('completed', 'canceled')
          or (r."status" = 'failed' and r."finished_at" < now() - interval '7 days'))
      or (x."status" = 'failed' and x."done_at" < now() - interval '7 days'));
  get diagnostics v_cleared = row_count;
  return jsonb_build_object('cleared', v_cleared, 'canceled', v_canceled, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."import_chunk_maintenance"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_maintenance"() to service_role;

-- Clears the content hash of the records of a source (and entity) that a run of
-- another mapper version last wrote, so the next import treats them as changed and
-- rewrites them through their target (a row a user changed since stays as it is, as
-- for any changed hash). Returns how many records it cleared.
create or replace function "better_supabase"."reapply_import_records"(tenant uuid, source text, mapper_version text, entity text default null)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  update "better_supabase"."import_records" x set "content_hash" = ''
  where x."tenant_id" = reapply_import_records.tenant and x."source" = reapply_import_records.source
    and (reapply_import_records.entity is null or x."entity" = reapply_import_records.entity)
    and x."content_hash" <> ''
    and (select r."mapper_version" from "better_supabase"."import_runs" r where r."id" = x."last_run_id") is distinct from reapply_import_records.mapper_version;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) to service_role;

-- The record map of a source as { entity, scope, key, role, hash, subjectType,
-- subjectId }, one object per record in key order, so a caller can compare what the
-- source sends with what was imported without reading the rows.
create or replace function "better_supabase"."export_import_hashes"(tenant uuid, source text, entity text default null)
returns setof jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('entity', x."entity", 'scope', x."scope", 'key', x."external_key", 'role', x."role",
    'hash', x."content_hash", 'subjectType', x."subject_type", 'subjectId', x."subject_id")
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes.tenant and x."source" = export_import_hashes.source
    and (export_import_hashes.entity is null or x."entity" = export_import_hashes.entity)
  order by x."entity", x."scope", x."external_key", x."role"
$$;
revoke execute on function "better_supabase"."export_import_hashes"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes"(uuid, text, text) to service_role;

-- Keyset-paginated record map of a source as typed columns, avoiding jsonb
-- construction and unbounded scans on large imports.
create or replace function "better_supabase"."export_import_hashes_page"(
  p_tenant_id uuid,
  p_source text,
  p_entity text default null,
  p_role text default null,
  p_after_entity text default null,
  p_after_scope text default null,
  p_after_key text default null,
  p_limit integer default 1000
)
returns table (
  entity text,
  scope text,
  external_key text,
  role text,
  content_hash text,
  subject_type text,
  subject_id text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    x."entity" as entity,
    x."scope" as scope,
    x."external_key" as external_key,
    x."role" as role,
    x."content_hash" as content_hash,
    x."subject_type" as subject_type,
    x."subject_id" as subject_id
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes_page.p_tenant_id
    and x."source" = export_import_hashes_page.p_source
    and (export_import_hashes_page.p_entity is null or x."entity" = export_import_hashes_page.p_entity)
    and (export_import_hashes_page.p_role is null or x."role" = export_import_hashes_page.p_role)
    and (
      export_import_hashes_page.p_after_entity is null
      or (x."entity", x."scope", x."external_key") > (
        export_import_hashes_page.p_after_entity,
        coalesce(export_import_hashes_page.p_after_scope, ''),
        coalesce(export_import_hashes_page.p_after_key, '')
      )
    )
  order by x."entity", x."scope", x."external_key", x."role"
  limit least(greatest(coalesce(export_import_hashes_page.p_limit, 1000), 1), 10000)
$$;
revoke execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."import_runs" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."import_records" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block-data imports
-- @bsb-hash sha256:b3b70731ac2580c40b791bbb3edbc34cb118577647dc2108cf4866a587c981b2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('imports', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block imports@4 managed
-- @bsb-hash sha256:1f927e0c23ff0d639cdcc659f333a760e6318c12f97d8ec5f452fd09937e9b31
-- Import runs and the external record map. import_upsert_batch writes items through the targets blocks and the app register, skips equal content, reports rows a user changed since the last import and marks missing keys on full runs. The dry run, parsing and mapping live in TypeScript.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."import_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source" text not null,
  "status" text not null default 'pending',
  "mapping" jsonb not null default '{}'::jsonb,
  "counts" jsonb not null default '{}'::jsonb,
  "errors" jsonb not null default '[]'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."import_runs" add column "dry_run" boolean not null default false;
alter table "better_supabase"."import_runs" add column "diff" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column "full" boolean not null default false;
alter table "better_supabase"."import_runs" add column "input_checksum" text;
alter table "better_supabase"."import_runs" add column "correlation_id" text;
alter table "better_supabase"."import_runs" add column "mapper_version" text;
alter table "better_supabase"."import_runs" add column "scope_aliases" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column "started_at" timestamptz;
alter table "better_supabase"."import_runs" add column "finished_at" timestamptz;
alter table "better_supabase"."import_runs" add column "plan" jsonb;
alter table "better_supabase"."import_runs" add column "outcome" text;
alter table "better_supabase"."import_runs" add column "lease_expires_at" timestamptz;
alter table "better_supabase"."import_runs" add column "heartbeat_at" timestamptz;
alter table "better_supabase"."import_runs" add column "staging_closed_at" timestamptz;
alter table "better_supabase"."import_runs" add constraint "bsb_import_runs_status"
  check ("status" in ('pending', 'running', 'completed', 'failed', 'canceled'));
alter table "better_supabase"."import_runs" enable row level security;
revoke all on "better_supabase"."import_runs" from public, anon, authenticated;
grant select on "better_supabase"."import_runs" to authenticated;
grant all on "better_supabase"."import_runs" to service_role;
create index "import_runs_tenant_idx" on "better_supabase"."import_runs" ("tenant_id");
-- One pending or running run per organization and source.
create unique index "import_runs_active_idx" on "better_supabase"."import_runs" ("tenant_id", "source") where "status" in ('pending', 'running');

create table "better_supabase"."import_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source" text not null,
  "scope" text not null default '',
  "entity" text not null,
  "external_key" text not null,
  "role" text not null default 'primary',
  "subject_type" text not null,
  "subject_id" text not null,
  "content_hash" text not null,
  "first_run_id" uuid not null,
  "last_run_id" uuid not null,
  "subject_imported_updated_at" timestamptz,
  "source_updated_at" timestamptz,
  "owned_hash" text,
  "went_missing_at" timestamptz,
  constraint "import_records_key" unique ("tenant_id", "source", "scope", "entity", "external_key", "role")
);
create index "import_records_subject_idx" on "better_supabase"."import_records" ("tenant_id", "subject_type", "subject_id");
create index "import_records_export_hashes_idx" on "better_supabase"."import_records" ("tenant_id", "source", "role", "entity", "scope", "external_key");
alter table "better_supabase"."import_records" enable row level security;
revoke all on "better_supabase"."import_records" from public, anon, authenticated;
grant select on "better_supabase"."import_records" to authenticated;
grant all on "better_supabase"."import_records" to service_role;
create table "better_supabase".import_refs (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null,
  "key" text not null,
  "payload" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  constraint import_refs_key unique ("tenant_id", "kind", "key")
);
alter table "better_supabase".import_refs enable row level security;
revoke all on "better_supabase".import_refs from public, anon, authenticated;
grant all on "better_supabase".import_refs to service_role;

create table "better_supabase"."import_chunks" (
  "run_id" uuid not null references "better_supabase"."import_runs" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "entity" text not null,
  "chunk" integer not null,
  "items" jsonb,
  "status" text not null default 'pending',
  "result" jsonb,
  "claimed_at" timestamptz,
  "done_at" timestamptz,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "chunk")
);
-- A done chunk keeps its result and drops its items (ADR 1223).
alter table "better_supabase"."import_chunks" alter column "items" drop not null;
alter table "better_supabase"."import_chunks" add constraint "bsb_import_chunks_status"
  check ("status" in ('pending', 'claimed', 'done', 'failed'));
alter table "better_supabase"."import_chunks" enable row level security;
revoke all on "better_supabase"."import_chunks" from public, anon, authenticated;
grant all on "better_supabase"."import_chunks" to service_role;
create index "import_chunks_tenant_idx" on "better_supabase"."import_chunks" ("tenant_id");
create index "import_chunks_open_idx" on "better_supabase"."import_chunks" ("run_id", "entity") where "status" <> 'done';


create table "better_supabase".import_run_issues (
  "id" uuid primary key default gen_random_uuid(),
  "run_id" uuid not null,
  "tenant_id" uuid not null,
  "source" text not null,
  "entity" text not null,
  "key" text not null,
  "kind" text not null,
  "code" text not null,
  "message" text not null,
  "created_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  constraint bsb_import_run_issues_kind check ("kind" in ('conflict', 'error', 'warning'))
);
create index import_run_issues_tenant_idx
  on "better_supabase".import_run_issues ("tenant_id");
create index import_run_issues_open_idx
  on "better_supabase".import_run_issues ("tenant_id", "source", "entity", "key")
  where "resolved_at" is null;
create index import_run_issues_run_idx
  on "better_supabase".import_run_issues ("run_id", "entity", "created_at", "id");
create index import_run_issues_page_idx
  on "better_supabase".import_run_issues ("run_id", "created_at", "id");
alter table "better_supabase".import_run_issues enable row level security;
revoke all on "better_supabase".import_run_issues from public, anon, authenticated;
grant all on "better_supabase".import_run_issues to service_role;

create table "better_supabase"."import_dry_run_keys" (
  "run_id" uuid not null,
  "tenant_id" uuid not null,
  "entity" text not null,
  "scope" text not null default '',
  "external_key" text not null,
  "action" text not null,
  "subject_type" text,
  "subject_id" text,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "scope", "external_key"),
  constraint bsb_import_dry_run_keys_action check ("action" in ('create', 'update', 'unchanged', 'conflict', 'error'))
);
create index import_dry_run_keys_tenant_idx on "better_supabase"."import_dry_run_keys" ("tenant_id");
alter table "better_supabase"."import_dry_run_keys" enable row level security;
revoke all on "better_supabase"."import_dry_run_keys" from public, anon, authenticated;
grant all on "better_supabase"."import_dry_run_keys" to service_role;

create or replace function "better_supabase"."start_import_run"(tenant uuid, source text, options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_options jsonb := coalesce(start_import_run.options, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', start_import_run.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if start_import_run.source is null or start_import_run.source = '' then
    raise exception 'an import run needs a source' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if jsonb_typeof(coalesce(v_options -> 'scopeAliases', '[]'::jsonb)) <> 'array' then
    raise exception 'scopeAliases must be an array of { scope, of, entities }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    insert into "better_supabase"."import_runs" as r ("tenant_id", "source", "mapping", "dry_run", "full", "input_checksum", "correlation_id", "mapper_version", "scope_aliases", "plan", "lease_expires_at", "created_by")
    values (
      start_import_run.tenant,
      start_import_run.source,
      coalesce(v_options -> 'mapping', '{}'::jsonb),
      coalesce((v_options ->> 'dryRun')::boolean, false),
      coalesce((v_options ->> 'full')::boolean, false),
      v_options ->> 'inputChecksum',
      v_options ->> 'correlationId',
      nullif(v_options ->> 'mapperVersion', ''),
      coalesce(v_options -> 'scopeAliases', '[]'::jsonb),
      v_options -> 'plan',
      now() + interval '30 seconds',
      auth.uid()
    )
    returning r."id" into v_id;
  exception when unique_violation then
    raise exception 'an import of this source is already pending or running' using errcode = '55P03', hint = 'IMPORT_RUN_ACTIVE';
  end;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) to authenticated, service_role;

-- The first release's entry point: a run without options.
create or replace function "better_supabase"."start_import"(tenant uuid, source text, mapping jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select "better_supabase"."start_import_run"(start_import.tenant, start_import.source, jsonb_build_object('mapping', coalesce(start_import.mapping, '{}'::jsonb)));
$$;
revoke execute on function "better_supabase"."start_import"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import"(uuid, text, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."get_import_run"(id uuid, include_details boolean default true)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = get_import_run.id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to read this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if coalesce(get_import_run.include_details, true) then
    return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', v_run."errors", 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
  end if;
  return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', '[]'::jsonb, 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', 0
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_import_run"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."get_import_run"(uuid, boolean) to authenticated, service_role;

-- Newest first. filters is { source, status (each a value or a list), sort,
-- direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749).
create or replace function "better_supabase"."list_import_runs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_import_runs.filters, '{}'::jsonb);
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
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('source', 'status') then
      raise exception 'facet is one of source, status' using errcode = '22023', hint = 'IMPORT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'source' then (r."source")::text when 'status' then (r."status")::text end) as v
      from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
      select 1 from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
revoke execute on function "better_supabase"."list_import_runs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_import_runs"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."cancel_import_run"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = cancel_import_run.id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to cancel this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'this import already finished' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "status" = 'canceled', "finished_at" = now()
  where r."id" = cancel_import_run.id;

  if v_run."dry_run" then
    delete from "better_supabase"."import_chunks" x where x."run_id" = cancel_import_run.id;
    delete from "better_supabase".import_run_issues i where i."run_id" = cancel_import_run.id;
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = cancel_import_run.id;
  end if;
  perform "better_supabase"."search_refresh_run"(cancel_import_run.id);
  return true;
end;
$$;
revoke execute on function "better_supabase"."cancel_import_run"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_import_run"(uuid) to authenticated, service_role;

-- The run moves from pending to running before the first batch, so a run
-- that dies mid-way is visible as running rather than pending.
create or replace function "better_supabase"."mark_import_running"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_runs" set "status" = 'running', "started_at" = now()
  where "id" = mark_import_running.id and "status" = 'pending';
  if not found then
    raise exception 'no pending import with this id' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."mark_import_running"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_import_running"(uuid) to service_role;

-- Closes a run whose rows the caller wrote itself (`defineImport` without a
-- target); `finish_import_run` closes a run that used `import_upsert_batch`.
create or replace function "better_supabase"."finish_import"(id uuid, status text, count integer, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_source text;
begin
  update "better_supabase"."import_runs" set "status" = finish_import.status,
    "finished_at" = now(),
    "counts" = case when finish_import.status = 'completed' then jsonb_build_object("source", jsonb_build_object('inserted', finish_import.count, 'updated', 0, 'unchanged', 0, 'conflicted', 0, 'missing', 0)) else "counts" end,
    "errors" = case when finish_import.error is null then "errors" else "errors" || jsonb_build_array(jsonb_build_object('entity', "source", 'key', null, 'code', 'IMPORT_ITEM_INVALID', 'message', finish_import.error)) end
  where "id" = finish_import.id
  returning "tenant_id", "source" into v_tenant, v_source;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if finish_import.status = 'failed' then
    perform "better_supabase".emit_event(
    'import.failed',
    jsonb_build_object('organizationId', v_tenant, 'id', finish_import.id, 'error', finish_import.error),
    'imports/' || finish_import.id::text,
    (v_tenant)::text,
    null,
    'better-supabase/imports'
  );
  else
    perform "better_supabase".emit_event(
    'import.completed',
    jsonb_build_object('organizationId', v_tenant, 'id', finish_import.id, 'count', finish_import.count),
    'imports/' || finish_import.id::text,
    (v_tenant)::text,
    null,
    'better-supabase/imports'
  );
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."finish_import"(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import"(uuid, text, integer, text) to service_role;

create or replace function "better_supabase"."import_note_issue"(run uuid, entity text, key text, kind text, code text, message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_note_issue.run;
  if v_tenant is null or import_note_issue.key is null or import_note_issue.key = '' then
    return;
  end if;
  insert into "better_supabase".import_run_issues ("run_id", "tenant_id", "source", "entity", "key", "kind", "code", "message")
  values (import_note_issue.run, v_tenant, v_source, import_note_issue.entity, import_note_issue.key, import_note_issue.kind, import_note_issue.code, import_note_issue.message);
end;
$$;

create or replace function "better_supabase"."import_note_warnings"(run uuid, entity text, warnings jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_warning jsonb;
begin
  if jsonb_typeof(import_note_warnings.warnings) is distinct from 'array' then
    return;
  end if;
  for v_warning in select value from jsonb_array_elements(import_note_warnings.warnings) loop
    perform "better_supabase"."import_note_issue"(
      import_note_warnings.run,
      import_note_warnings.entity,
      coalesce(v_warning ->> 'key', ''),
      'warning',
      coalesce(v_warning ->> 'code', 'IMPORT_WARNING'),
      coalesce(v_warning ->> 'message', '')
    );
  end loop;
end;
$$;
revoke execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) from public, anon, authenticated;
-- process_import_dry_run (security invoker, service role) re-records a dry
-- run's issues after its rollback.
grant execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) to service_role;
grant execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) to service_role;

create or replace function "better_supabase"."import_clear_issues"(run uuid, entity text, key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_clear_issues.run;
  if v_tenant is null then
    return;
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = v_tenant and i."source" = v_source
    and i."entity" = import_clear_issues.entity and i."key" = import_clear_issues.key
    and i."resolved_at" is null;
end;
$$;
revoke execute on function "better_supabase"."import_clear_issues"(uuid, text, text) from public, anon, authenticated;

-- Pages the issues of one run by keyset on (created_at, id): pass the previous page's next_cursor as
-- after; there is no offset (ADR 1357). The total counts at most 10,000 rows and is null on a
-- keyset page, so a caller keeps the one it read on the first page.

create or replace function "better_supabase"."list_import_issues"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_issues.row_limit, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_total integer;
  v_rows jsonb;
  v_next text;
  v_found integer;
begin
  select r."tenant_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_issues.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import issues' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_issues.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  else
    select count(*) into v_total from (
      select 1 from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
      limit 10001
    ) c;
  end if;
  select coalesce(jsonb_agg(to_jsonb(t) - 'id' - 'n' order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."kind", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object(
    'rows', v_rows,
    'total', case when v_total is null then null else least(v_total, 10000) end,
    'capped', coalesce(v_total > 10000, false),
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) to authenticated, service_role;

-- Every conflict of one run, paged by keyset on (created_at, id), where a batch's
-- conflictKeys stops at 100. Pass the previous page's next_cursor as after.
create or replace function "better_supabase"."list_import_conflicts"(run uuid, entity text default null, after text default null, row_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_conflicts.row_limit, 100), 1), 1000);
  v_after_at timestamptz;
  v_after_id uuid;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_conflicts.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import conflicts' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_conflicts.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('entity', t."entity", 'key', t."key", 'code', t."code", 'message', t."message", 'createdAt', t."created_at", 'resolvedAt', t."resolved_at") order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_conflicts.run and i."kind" = 'conflict'
        and (list_import_conflicts.entity is null or i."entity" = list_import_conflicts.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object('rows', v_rows, 'next_cursor', case when v_found > v_limit then v_next else null end);
end;
$$;
revoke execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) to authenticated, service_role;

-- Counts and the changed fields of a dry run, paged by position in the diff: pass the previous
-- page's next_cursor as after; there is no offset (ADR 1357).

create or replace function "better_supabase"."list_import_diff"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_counts jsonb;
  v_diff jsonb;
  v_limit integer := least(greatest(coalesce(list_import_diff.row_limit, 50), 1), 200);
  v_after integer := 0;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id", r."counts", r."diff" into v_tenant, v_counts, v_diff from "better_supabase"."import_runs" r where r."id" = list_import_diff.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list the import diff' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_diff.after is not null then
    if list_import_diff.after !~ '^[0-9]{1,9}$' then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_after := list_import_diff.after::integer;
  end if;
  select coalesce(jsonb_agg(d.value order by d.ord) filter (where d.n <= v_limit), '[]'::jsonb),
    count(*),
    max(d.ord::text) filter (where d.n = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.value, p.ord, row_number() over (order by p.ord) as n
    from (
      select e.value, e.ord
      from jsonb_array_elements(coalesce(v_diff, '[]'::jsonb)) with ordinality e(value, ord)
      where e.ord > v_after
        and (list_import_diff.entity is null or e.value ->> 'entity' = list_import_diff.entity)
      order by e.ord
      limit v_limit + 1
    ) p
  ) d;
  return jsonb_build_object(
    'counts', case when list_import_diff.entity is null then v_counts else coalesce(v_counts -> list_import_diff.entity, '{}'::jsonb) end,
    'rows', v_rows,
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) to authenticated, service_role;

create or replace function "better_supabase"."resolve_import_conflict"(tenant uuid, source text, entity text, key text, action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_import_conflict.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to resolve an import conflict' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if resolve_import_conflict.action = 'keep' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = now()
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  elsif resolve_import_conflict.action = 'overwrite' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = null, "owned_hash" = null
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  else
    raise exception 'action must be keep or overwrite' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = resolve_import_conflict.tenant
    and i."source" = resolve_import_conflict.source
    and i."entity" = resolve_import_conflict.entity
    and i."key" = resolve_import_conflict.key
    and i."kind" = 'conflict'
    and i."resolved_at" is null;
  get diagnostics v_resolved = row_count;
  return jsonb_build_object('action', resolve_import_conflict.action, 'resolved', v_resolved);
end;
$$;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to service_role;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."import_integrity"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_checks jsonb := '[]'::jsonb;
  v_name text;
  v_severity text;
  v_count integer;
  v_ids jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', import_integrity.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to check this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  for v_name, v_severity, v_count, v_ids in
    select 'duplicate_keys', 'error', count(*)::integer, coalesce(jsonb_agg(sample), '[]'::jsonb) from (
      select min(d."id"::text) as sample from "better_supabase"."import_records" d
      where d."tenant_id" = import_integrity.tenant
        and (import_integrity.source is null or d."source" = import_integrity.source)
      group by d."entity", d."external_key"
      having count(distinct d."subject_id") > 1
    ) q
    union all
    select 'unbalanced_ledger', 'error', count(*)::integer, coalesce(jsonb_agg(sample), '[]'::jsonb) from (
      select e."transaction_id"::text as sample from "better_supabase"."ledger_entries" e
      join "better_supabase"."ledger_transactions" y on y."id" = e."transaction_id"
      where y."tenant_id" = import_integrity.tenant
      group by e."transaction_id"
      having sum(e."amount") <> 0
    ) q
    union all
    select 'negative_invoice', 'warning', count(*)::integer, coalesce(jsonb_agg("id"::text), '[]'::jsonb) from "better_supabase"."invoices" where "tenant_id" = import_integrity.tenant and "total" < 0 and "kind"::text is distinct from 'credit_note'
    union all
    select 'issued_without_number', 'warning', count(*)::integer, coalesce(jsonb_agg("id"::text), '[]'::jsonb) from "better_supabase"."invoices" where "tenant_id" = import_integrity.tenant and "status"::text in ('issued', 'partially_paid', 'paid') and nullif("identifier"::text, '') is null
    union all
    select 'open_items_drift', 'error', jsonb_array_length(d.rows)::integer, (
        select coalesce(jsonb_agg(r ->> 'documentId'), '[]'::jsonb) from jsonb_array_elements(d.rows) r
      ) from (select "better_supabase"."open_items_drift_rows"(import_integrity.tenant) as rows) d
    union all
    select 'archived_without_date', 'warning', count(*)::integer, coalesce(jsonb_agg("id"::text), '[]'::jsonb) from "better_supabase"."companies" where "tenant_id" = import_integrity.tenant and "lifecycle"::text = 'archived' and "archived_at" is null
  loop
    v_checks := v_checks || jsonb_build_array(jsonb_build_object(
      'name', v_name, 'severity', v_severity, 'count', v_count, 'ids', coalesce(v_ids, '[]'::jsonb)));
  end loop;
  return jsonb_build_object('checks', v_checks);
end;
$$;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to service_role;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to authenticated, service_role;

create table "better_supabase".import_sources (
  "id" text primary key,
  "label_key" text not null,
  "description_key" text not null,
  "file_types" text[] not null default '{}',
  "entities" text[] not null default '{}',
  "docs_link" text
);
alter table "better_supabase".import_sources enable row level security;
revoke all on "better_supabase".import_sources from public, anon, authenticated;
grant all on "better_supabase".import_sources to service_role;

create or replace function "better_supabase"."register_import_source"(id text, label_key text, description_key text, file_types text[], entities text[], docs_link text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'not allowed to register an import source' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  insert into "better_supabase".import_sources ("id", "label_key", "description_key", "file_types", "entities", "docs_link")
  values (register_import_source.id, register_import_source.label_key, register_import_source.description_key,
    coalesce(register_import_source.file_types, '{}'), coalesce(register_import_source.entities, '{}'), register_import_source.docs_link)
  on conflict ("id") do update set
    "label_key" = excluded."label_key",
    "description_key" = excluded."description_key",
    "file_types" = excluded."file_types",
    "entities" = excluded."entities",
    "docs_link" = excluded."docs_link";
end;
$$;
revoke execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) from public, anon, authenticated;
grant execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) to service_role;

create or replace function "better_supabase"."list_import_sources"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s."id", 'labelKey', s."label_key", 'descriptionKey', s."description_key",
    'fileTypes', s."file_types", 'entities', s."entities", 'docsLink', s."docs_link"
  ) order by s."id"), '[]'::jsonb)
  from "better_supabase".import_sources s
$$;
revoke execute on function "better_supabase"."list_import_sources"() from public, anon;
grant execute on function "better_supabase"."list_import_sources"() to authenticated, service_role;

-- Every run of the tenant, whoever started it: the CLI, an API or the UI.
-- Needs the permission that lists the tenant's runs.
create or replace function "better_supabase"."list_import_source_runs"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_source_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', r."id", 'source', r."source", 'status', r."status", 'createdAt', r."created_at"
    ) order by r."created_at" desc), '[]'::jsonb)
    from "better_supabase"."import_runs" r
    where r."tenant_id" = list_import_source_runs.tenant
      and (list_import_source_runs.source is null or r."source" = list_import_source_runs.source)
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_source_runs"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_import_source_runs"(uuid, text) to authenticated, service_role;


-- Writes the items of one entity: an unknown key inserts, an equal hash is
-- unchanged and writes nothing, a changed hash updates unless the row changed
-- after the last import (conflicted). Returns the counts and the item errors.
create or replace function "better_supabase"."import_apply_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_apply_batch.run;
  v_entity text := import_apply_batch.entity;
  v_items jsonb := import_apply_batch.items;
  v_run "better_supabase"."import_runs";
  v_item jsonb;
  v_call jsonb;
  v_key text;
  v_scope text;
  v_data jsonb;
  v_hash text;
  v_source_at timestamptz;
  v_diff jsonb := '[]'::jsonb;
  v_rec "better_supabase"."import_records";
  v_other text;
  v_found boolean;
  v_done boolean;
  v_subject_id text;
  v_subject_type text;
  v_current timestamptz;
  v_owned text;
  v_natural text;
  v_ref_map jsonb := '{}'::jsonb;
  v_resolved jsonb := '{}'::jsonb;
  v_out jsonb;
  v_subjects jsonb;
  v_subject jsonb;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
  v_conflicted integer := 0;
  v_conflict_keys jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_issue text;
  v_message text;
  v_hint text;
  v_isolate boolean := false;
  v_clear_keys text[] := '{}';
  v_known jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_slot text;
  v_pending jsonb[] := '{}';
  v_calls jsonb[] := '{}';
  v_pending_keys jsonb := '{}'::jsonb;
  v_raw jsonb;
  v_results jsonb[];
  v_p jsonb;
  v_i integer;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if v_entity <> all (array['organization_profile', 'attachment', 'data_lifecycle_row', 'field_value', 'supplier_item', 'product_identifier', 'discount_group', 'discount_rule', 'party_discount_group', 'product', 'product_category', 'stock_count', 'stock_allocation', 'stock_serial', 'order', 'pipeline', 'pipeline_stage', 'payment_term', 'document_delivery_preference', 'party', 'party_contact', 'contact_method', 'party_location', 'party_bank_account', 'activity', 'deal', 'quote', 'invoice', 'credit_note', 'open_item', 'invoice_allocation', 'meter_reading', 'due_check', 'asset', 'asset_identifier', 'accounting_account', 'accounting_journal', 'accounting_entry', 'accounting_opening_balance', 'tax_code', 'tax_rate', 'document_template', 'document_text_block']::text[]) then
    raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
  end if;
  if jsonb_typeof(v_items) <> 'array' then
    raise exception 'items must be an array of { key, scope, data, refs }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  v_ref_map := coalesce((
    select jsonb_object_agg(hit.field || chr(31) || hit.scope || chr(31) || hit.key, hit.subject)
    from (
      select distinct on (wanted.field, wanted.scope, wanted.key)
        wanted.field, wanted.scope, wanted.key, found."subject_id" as subject
      from (
        select distinct ref.field, ref.entity, coalesce(item.value ->> 'scope', '') as scope, item.value -> 'refs' ->> ref.field as key
        from jsonb_array_elements(v_items) item(value)
        cross join (values ('supplier', 'supplier', 'supplier_item'), ('customer', 'customer', 'supplier_item'), ('tax', 'tax_code', 'product'), ('product', 'product', 'product_category'), ('category', 'category', 'product_category'), ('pipeline', 'pipeline', 'pipeline_stage'), ('billTo', 'party', 'party'), ('company', 'party', 'party_contact'), ('person', 'party', 'party_contact'), ('party', 'party', 'contact_method'), ('party', 'party', 'party_location'), ('party', 'party', 'party_bank_account'), ('deal', 'deal', 'activity'), ('person', 'party', 'activity'), ('company', 'party', 'activity'), ('company', 'party', 'deal'), ('person', 'party', 'deal'), ('pipeline', 'pipeline', 'deal'), ('stage', 'pipeline_stage', 'deal'), ('asset', 'asset', 'due_check'), ('asset', 'asset', 'asset_identifier')) as ref(field, entity, target)
        where ref.target = v_entity
      ) wanted
      join "better_supabase"."import_records" found
        on found."tenant_id" = v_run."tenant_id"
        and found."source" = v_run."source"
        and found."entity" = wanted.entity
        and found."external_key" = wanted.key
        and found."role" = 'primary'
        and (found."scope" = wanted.scope or found."scope" in (
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = wanted.scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? wanted.entity)
        ))
      where wanted.key is not null
      order by wanted.field, wanted.scope, wanted.key, (found."scope" = wanted.scope) desc
    ) hit
  ), '{}'::jsonb);
  v_known := coalesce((
    select jsonb_object_agg(k."scope" || chr(31) || k."external_key", to_jsonb(k))
    from "better_supabase"."import_records" k
    where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
      and k."entity" = v_entity and k."role" = 'primary'
      and (k."scope", k."external_key") in (
        select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(v_items) e
      )
  ), '{}'::jsonb);

  -- Happy path runs the whole batch inside one subtransaction to avoid
  -- exceeding Postgres's 64-entry subtransaction cache; any failure rolls
  -- back and replays row-by-row with per-item isolation.
  loop
    v_diff := '[]'::jsonb;
    v_inserted := 0;
    v_updated := 0;
    v_unchanged := 0;
    v_conflicted := 0;
    v_conflict_keys := '[]'::jsonb;
    v_errors := '[]'::jsonb;
    v_warnings := '[]'::jsonb;
    v_clear_keys := '{}';
    v_seen := '{}'::jsonb;
    v_pending := '{}';
    v_calls := '{}';
    v_pending_keys := '{}'::jsonb;
    begin
      for v_item in
        select e.value from jsonb_array_elements(v_items) e
        order by e.value #>> '{data,orderBy}', e.value #>> '{data,readAt}', e.value ->> 'key'
      loop
        v_issue := null;
        v_key := v_item ->> 'key';
        v_scope := coalesce(v_item ->> 'scope', '');
        v_data := v_item -> 'data';

        if v_key is null or v_key = '' or jsonb_typeof(v_data) is distinct from 'object' then
          v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', 'IMPORT_ITEM_INVALID', 'message', 'an item needs a key and a data object'));
          perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', 'IMPORT_ITEM_INVALID', 'an item needs a key and a data object');
          continue;
        end if;

        if v_pending_keys ? (v_scope || chr(31) || v_key) then
          if cardinality(v_pending) > 0 then
          if not v_isolate then
            case v_entity
          when 'product' then
            v_subject_type := 'product';
            v_raw := "better_supabase"."import_product_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_count' then
            v_subject_type := 'stock_count';
            v_raw := "better_supabase"."import_stock_count_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_allocation' then
            v_subject_type := 'stock_allocation';
            v_raw := "better_supabase"."import_stock_allocation_batch"(v_run_id, to_jsonb(v_calls));
        when 'party' then
            v_subject_type := 'party';
            v_raw := "better_supabase"."import_party_batch"(v_run_id, to_jsonb(v_calls));
            else
              v_raw := null;
            end case;
            if jsonb_typeof(v_raw) is distinct from 'array' or jsonb_array_length(v_raw) <> cardinality(v_pending) then
              raise exception 'a batch target returns one result per item' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
            end if;
            v_results := array(select e.value from jsonb_array_elements(v_raw) e);
            for v_i in 1 .. cardinality(v_pending) loop
              v_p := v_pending[v_i];
              v_key := v_p ->> 'key';
              v_scope := v_p ->> 'scope';
              v_hash := v_p ->> 'hash';
              v_found := (v_p ->> 'found')::boolean;
              v_subject_id := v_p ->> 'subjectId';
              v_out := v_results[v_i];
              if jsonb_typeof(v_out) = 'object' and v_out ? 'error' then
                raise exception '%', coalesce(v_out -> 'error' ->> 'message', 'the import target refused the item')
                  using hint = coalesce(v_out -> 'error' ->> 'code', 'IMPORT_ITEM_INVALID');
              end if;
              v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
            end loop;
          else
            begin
              case v_entity
          when 'product' then
            v_subject_type := 'product';
            v_raw := "better_supabase"."import_product_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_count' then
            v_subject_type := 'stock_count';
            v_raw := "better_supabase"."import_stock_count_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_allocation' then
            v_subject_type := 'stock_allocation';
            v_raw := "better_supabase"."import_stock_allocation_batch"(v_run_id, to_jsonb(v_calls));
        when 'party' then
            v_subject_type := 'party';
            v_raw := "better_supabase"."import_party_batch"(v_run_id, to_jsonb(v_calls));
              else
                v_raw := null;
              end case;
              if jsonb_typeof(v_raw) is distinct from 'array' or jsonb_array_length(v_raw) <> cardinality(v_pending) then
                raise exception 'a batch target returns one result per item' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
              end if;
              v_results := array(select e.value from jsonb_array_elements(v_raw) e);
            exception when others then
              v_results := null;
            end;
            for v_i in 1 .. cardinality(v_pending) loop
              v_p := v_pending[v_i];
              v_key := v_p ->> 'key';
              v_scope := v_p ->> 'scope';
              v_hash := v_p ->> 'hash';
              v_found := (v_p ->> 'found')::boolean;
              v_subject_id := v_p ->> 'subjectId';
              begin
                if v_results is null then
                  v_call := v_calls[v_i];
                  case v_entity
      when 'organization_profile' then
        v_subject_type := 'organization_profile';
        v_out := "better_supabase"."import_organization_profile"(v_run_id, v_call, v_subject_id);
      when 'attachment' then
        v_subject_type := 'attachment';
        v_out := "better_supabase"."import_attachment"(v_run_id, v_call, v_subject_id);
      when 'data_lifecycle_row' then
        v_subject_type := 'data_lifecycle_row';
        v_out := "better_supabase"."restore_data_row"(v_run_id, v_call, v_subject_id);
      when 'field_value' then
        v_subject_type := 'field_value';
        v_out := "better_supabase"."import_field_value"(v_run_id, v_call, v_subject_id);
      when 'supplier_item' then
        v_subject_type := 'supplier_item';
        v_out := "better_supabase"."import_supplier_item"(v_run_id, v_call, v_subject_id);
      when 'product_identifier' then
        v_subject_type := 'product_identifier';
        v_out := "better_supabase"."import_product_identifier"(v_run_id, v_call, v_subject_id);
      when 'discount_group' then
        v_subject_type := 'discount_group';
        v_out := "better_supabase"."import_discount_group"(v_run_id, v_call, v_subject_id);
      when 'discount_rule' then
        v_subject_type := 'discount_rule';
        v_out := "better_supabase"."import_discount_rule"(v_run_id, v_call, v_subject_id);
      when 'party_discount_group' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party_discount_group"(v_run_id, v_call, v_subject_id);
      when 'product' then
        v_subject_type := 'product';
        v_out := "better_supabase"."import_product"(v_run_id, v_call, v_subject_id);
      when 'product_category' then
        v_subject_type := 'product_category';
        v_out := "better_supabase"."import_product_category"(v_run_id, v_call, v_subject_id);
      when 'stock_count' then
        v_subject_type := 'stock_count';
        v_out := "better_supabase"."import_stock_count"(v_run_id, v_call, v_subject_id);
      when 'stock_allocation' then
        v_subject_type := 'stock_allocation';
        v_out := "better_supabase"."import_stock_allocation"(v_run_id, v_call, v_subject_id);
      when 'stock_serial' then
        v_subject_type := 'stock_serial';
        v_out := "better_supabase"."import_stock_serial"(v_run_id, v_call, v_subject_id);
      when 'order' then
        v_subject_type := 'order';
        v_out := "better_supabase"."import_order"(v_run_id, v_call, v_subject_id);
      when 'pipeline' then
        v_subject_type := 'pipeline';
        v_out := "better_supabase"."import_pipeline"(v_run_id, v_call, v_subject_id);
      when 'pipeline_stage' then
        v_subject_type := 'pipeline_stage';
        v_out := "better_supabase"."import_pipeline_stage"(v_run_id, v_call, v_subject_id);
      when 'payment_term' then
        v_subject_type := 'payment_term';
        v_out := "better_supabase"."import_payment_term"(v_run_id, v_call, v_subject_id);
      when 'document_delivery_preference' then
        v_subject_type := 'document_delivery_preference';
        v_out := "better_supabase"."import_document_delivery_preference"(v_run_id, v_call, v_subject_id);
      when 'party' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party"(v_run_id, v_call, v_subject_id);
      when 'party_contact' then
        v_subject_type := 'party_contact';
        v_out := "better_supabase"."import_party_contact"(v_run_id, v_call, v_subject_id);
      when 'contact_method' then
        v_subject_type := 'contact_method';
        v_out := "better_supabase"."import_contact_method"(v_run_id, v_call, v_subject_id);
      when 'party_location' then
        v_subject_type := 'party_location';
        v_out := "better_supabase"."import_party_location"(v_run_id, v_call, v_subject_id);
      when 'party_bank_account' then
        v_subject_type := 'party_bank_account';
        v_out := "better_supabase"."import_party_bank_account"(v_run_id, v_call, v_subject_id);
      when 'activity' then
        v_subject_type := 'activity';
        v_out := "better_supabase"."import_activity"(v_run_id, v_call, v_subject_id);
      when 'deal' then
        v_subject_type := 'deal';
        v_out := "better_supabase"."import_deal"(v_run_id, v_call, v_subject_id);
      when 'quote' then
        v_subject_type := 'quote';
        v_out := "better_supabase"."import_quote"(v_run_id, v_call, v_subject_id);
      when 'invoice' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_invoice"(v_run_id, v_call, v_subject_id);
      when 'credit_note' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_credit_note"(v_run_id, v_call, v_subject_id);
      when 'open_item' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_open_item"(v_run_id, v_call, v_subject_id);
      when 'invoice_allocation' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_allocation"(v_run_id, v_call, v_subject_id);
      when 'meter_reading' then
        v_subject_type := 'meter_reading';
        v_out := "better_supabase"."import_meter_reading"(v_run_id, v_call, v_subject_id);
      when 'due_check' then
        v_subject_type := 'due_check';
        v_out := "better_supabase"."import_due_check"(v_run_id, v_call, v_subject_id);
      when 'asset' then
        v_subject_type := 'asset';
        v_out := "better_supabase"."import_asset"(v_run_id, v_call, v_subject_id);
      when 'asset_identifier' then
        v_subject_type := 'asset_identifier';
        v_out := "better_supabase"."import_asset_identifier"(v_run_id, v_call, v_subject_id);
      when 'accounting_account' then
        v_subject_type := 'accounting_account';
        v_out := "better_supabase"."import_accounting_account"(v_run_id, v_call, v_subject_id);
      when 'accounting_journal' then
        v_subject_type := 'accounting_journal';
        v_out := "better_supabase"."import_accounting_journal"(v_run_id, v_call, v_subject_id);
      when 'accounting_entry' then
        v_subject_type := 'accounting_entry';
        v_out := "better_supabase"."import_accounting_entry"(v_run_id, v_call, v_subject_id);
      when 'accounting_opening_balance' then
        v_subject_type := 'accounting_opening_balance';
        v_out := "better_supabase"."import_accounting_opening_balance"(v_run_id, v_call, v_subject_id);
      when 'tax_code' then
        v_subject_type := 'tax_code';
        v_out := "better_supabase"."import_tax_code"(v_run_id, v_call, v_subject_id);
      when 'tax_rate' then
        v_subject_type := 'tax_rate';
        v_out := "better_supabase"."import_tax_rate"(v_run_id, v_call, v_subject_id);
      when 'document_template' then
        v_subject_type := 'document_template';
        v_out := "better_supabase"."import_document_template"(v_run_id, v_call, v_subject_id);
      when 'document_text_block' then
        v_subject_type := 'document_text_block';
        v_out := "better_supabase"."import_document_text_block"(v_run_id, v_call, v_subject_id);
      else
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
    end case;
                else
                  v_out := v_results[v_i];
                  if jsonb_typeof(v_out) = 'object' and v_out ? 'error' then
                    raise exception '%', coalesce(v_out -> 'error' ->> 'message', 'the import target refused the item')
                      using hint = coalesce(v_out -> 'error' ->> 'code', 'IMPORT_ITEM_INVALID');
                  end if;
                end if;
                v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
              exception when others then
                get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
                v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
              end;
            end loop;
          end if;
          v_pending := '{}';
          v_calls := '{}';
          v_pending_keys := '{}'::jsonb;
        end if;
        end if;

        if not v_isolate then
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        case v_entity
        when 'pipeline' then
          v_natural := "better_supabase"."pipeline_id"(v_run."tenant_id", v_item);
        when 'party_bank_account' then
          v_natural := "better_supabase"."party_bank_account_id"(v_run."tenant_id", v_item);
          else null;
        end case;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        case v_entity
        when 'organization_profile' then
          v_current := "better_supabase"."organization_profile_updated_at"(v_rec."subject_id");
        when 'supplier_item' then
          v_current := "better_supabase"."supplier_item_updated_at"(v_rec."subject_id");
        when 'product_identifier' then
          v_current := "better_supabase"."product_identifier_updated_at"(v_rec."subject_id");
        when 'discount_group' then
          v_current := "better_supabase"."discount_group_updated_at"(v_rec."subject_id");
        when 'discount_rule' then
          v_current := "better_supabase"."discount_rule_updated_at"(v_rec."subject_id");
        when 'product' then
          v_current := "better_supabase"."product_updated_at"(v_rec."subject_id");
        when 'product_category' then
          v_current := "better_supabase"."product_category_updated_at"(v_rec."subject_id");
        when 'stock_count' then
          v_current := "better_supabase"."stock_count_updated_at"(v_rec."subject_id");
        when 'stock_allocation' then
          v_current := "better_supabase"."stock_allocation_updated_at"(v_rec."subject_id");
        when 'stock_serial' then
          v_current := "better_supabase"."stock_serial_updated_at"(v_rec."subject_id");
        when 'order' then
          v_current := "better_supabase"."order_updated_at"(v_rec."subject_id");
        when 'pipeline' then
          v_current := "better_supabase"."pipeline_updated_at"(v_rec."subject_id");
        when 'pipeline_stage' then
          v_current := "better_supabase"."pipeline_stage_updated_at"(v_rec."subject_id");
        when 'payment_term' then
          v_current := "better_supabase"."payment_term_updated_at"(v_rec."subject_id");
        when 'document_delivery_preference' then
          v_current := "better_supabase"."document_delivery_preference_updated_at"(v_rec."subject_id");
        when 'party' then
          v_current := "better_supabase"."party_updated_at"(v_rec."subject_id");
        when 'party_contact' then
          v_current := "better_supabase"."party_contact_updated_at"(v_rec."subject_id");
        when 'contact_method' then
          v_current := "better_supabase"."contact_method_updated_at"(v_rec."subject_id");
        when 'party_location' then
          v_current := "better_supabase"."party_location_updated_at"(v_rec."subject_id");
        when 'party_bank_account' then
          v_current := "better_supabase"."party_bank_account_updated_at"(v_rec."subject_id");
        when 'activity' then
          v_current := "better_supabase"."activity_updated_at"(v_rec."subject_id");
        when 'deal' then
          v_current := "better_supabase"."deal_updated_at"(v_rec."subject_id");
        when 'quote' then
          v_current := "better_supabase"."quote_updated_at"(v_rec."subject_id");
        when 'invoice' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'credit_note' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'open_item' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'invoice_allocation' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'due_check' then
          v_current := "better_supabase"."due_check_updated_at"(v_rec."subject_id");
        when 'asset' then
          v_current := "better_supabase"."asset_updated_at"(v_rec."subject_id");
        when 'asset_identifier' then
          v_current := "better_supabase"."asset_identifier_updated_at"(v_rec."subject_id");
        when 'tax_code' then
          v_current := "better_supabase"."tax_code_updated_at"(v_rec."subject_id");
        when 'document_template' then
          v_current := "better_supabase"."document_template_updated_at"(v_rec."subject_id");
        when 'document_text_block' then
          v_current := "better_supabase"."document_text_block_updated_at"(v_rec."subject_id");
          else null;
        end case;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        v_resolved := coalesce((
    select jsonb_object_agg(ref.field, v_ref_map ->> (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field)))
    from (values ('supplier', 'supplier', 'supplier_item'), ('customer', 'customer', 'supplier_item'), ('tax', 'tax_code', 'product'), ('product', 'product', 'product_category'), ('category', 'category', 'product_category'), ('pipeline', 'pipeline', 'pipeline_stage'), ('billTo', 'party', 'party'), ('company', 'party', 'party_contact'), ('person', 'party', 'party_contact'), ('party', 'party', 'contact_method'), ('party', 'party', 'party_location'), ('party', 'party', 'party_bank_account'), ('deal', 'deal', 'activity'), ('person', 'party', 'activity'), ('company', 'party', 'activity'), ('company', 'party', 'deal'), ('person', 'party', 'deal'), ('pipeline', 'pipeline', 'deal'), ('stage', 'pipeline_stage', 'deal'), ('asset', 'asset', 'due_check'), ('asset', 'asset', 'asset_identifier')) as ref(field, entity, target)
    where ref.target = v_entity
      and v_item -> 'refs' ->> ref.field is not null
      and v_ref_map ? (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field))
  ), '{}'::jsonb);
  v_warnings := v_warnings || coalesce((
    select jsonb_agg(jsonb_build_object(
      'entity', v_entity,
      'key', v_item -> 'refs' ->> ref.field,
      'code', 'IMPORT_REF_MISSING',
      'message', 'missing ref ' || ref.field
    ))
    from (values ('supplier', 'supplier', 'supplier_item'), ('customer', 'customer', 'supplier_item'), ('tax', 'tax_code', 'product'), ('product', 'product', 'product_category'), ('category', 'category', 'product_category'), ('pipeline', 'pipeline', 'pipeline_stage'), ('billTo', 'party', 'party'), ('company', 'party', 'party_contact'), ('person', 'party', 'party_contact'), ('party', 'party', 'contact_method'), ('party', 'party', 'party_location'), ('party', 'party', 'party_bank_account'), ('deal', 'deal', 'activity'), ('person', 'party', 'activity'), ('company', 'party', 'activity'), ('company', 'party', 'deal'), ('person', 'party', 'deal'), ('pipeline', 'pipeline', 'deal'), ('stage', 'pipeline_stage', 'deal'), ('asset', 'asset', 'due_check'), ('asset', 'asset', 'asset_identifier')) as ref(field, entity, target)
    where ref.target = v_entity
      and v_item -> 'refs' ->> ref.field is not null
      and not (v_ref_map ? (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field)))
  ), '[]'::jsonb);
  v_call := v_call || jsonb_build_object('resolved', v_resolved);
        if v_entity = any (array['product', 'stock_count', 'stock_allocation', 'party']::text[]) then
            v_pending := v_pending || jsonb_build_object('subjectId', v_subject_id, 'found', v_found, 'key', v_key, 'scope', v_scope, 'hash', v_hash);
            v_calls := v_calls || (v_call || jsonb_build_object('subjectId', v_subject_id));
            v_pending_keys := v_pending_keys || jsonb_build_object(v_scope || chr(31) || v_key, true);
          else
            case v_entity
      when 'organization_profile' then
        v_subject_type := 'organization_profile';
        v_out := "better_supabase"."import_organization_profile"(v_run_id, v_call, v_subject_id);
      when 'attachment' then
        v_subject_type := 'attachment';
        v_out := "better_supabase"."import_attachment"(v_run_id, v_call, v_subject_id);
      when 'data_lifecycle_row' then
        v_subject_type := 'data_lifecycle_row';
        v_out := "better_supabase"."restore_data_row"(v_run_id, v_call, v_subject_id);
      when 'field_value' then
        v_subject_type := 'field_value';
        v_out := "better_supabase"."import_field_value"(v_run_id, v_call, v_subject_id);
      when 'supplier_item' then
        v_subject_type := 'supplier_item';
        v_out := "better_supabase"."import_supplier_item"(v_run_id, v_call, v_subject_id);
      when 'product_identifier' then
        v_subject_type := 'product_identifier';
        v_out := "better_supabase"."import_product_identifier"(v_run_id, v_call, v_subject_id);
      when 'discount_group' then
        v_subject_type := 'discount_group';
        v_out := "better_supabase"."import_discount_group"(v_run_id, v_call, v_subject_id);
      when 'discount_rule' then
        v_subject_type := 'discount_rule';
        v_out := "better_supabase"."import_discount_rule"(v_run_id, v_call, v_subject_id);
      when 'party_discount_group' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party_discount_group"(v_run_id, v_call, v_subject_id);
      when 'product' then
        v_subject_type := 'product';
        v_out := "better_supabase"."import_product"(v_run_id, v_call, v_subject_id);
      when 'product_category' then
        v_subject_type := 'product_category';
        v_out := "better_supabase"."import_product_category"(v_run_id, v_call, v_subject_id);
      when 'stock_count' then
        v_subject_type := 'stock_count';
        v_out := "better_supabase"."import_stock_count"(v_run_id, v_call, v_subject_id);
      when 'stock_allocation' then
        v_subject_type := 'stock_allocation';
        v_out := "better_supabase"."import_stock_allocation"(v_run_id, v_call, v_subject_id);
      when 'stock_serial' then
        v_subject_type := 'stock_serial';
        v_out := "better_supabase"."import_stock_serial"(v_run_id, v_call, v_subject_id);
      when 'order' then
        v_subject_type := 'order';
        v_out := "better_supabase"."import_order"(v_run_id, v_call, v_subject_id);
      when 'pipeline' then
        v_subject_type := 'pipeline';
        v_out := "better_supabase"."import_pipeline"(v_run_id, v_call, v_subject_id);
      when 'pipeline_stage' then
        v_subject_type := 'pipeline_stage';
        v_out := "better_supabase"."import_pipeline_stage"(v_run_id, v_call, v_subject_id);
      when 'payment_term' then
        v_subject_type := 'payment_term';
        v_out := "better_supabase"."import_payment_term"(v_run_id, v_call, v_subject_id);
      when 'document_delivery_preference' then
        v_subject_type := 'document_delivery_preference';
        v_out := "better_supabase"."import_document_delivery_preference"(v_run_id, v_call, v_subject_id);
      when 'party' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party"(v_run_id, v_call, v_subject_id);
      when 'party_contact' then
        v_subject_type := 'party_contact';
        v_out := "better_supabase"."import_party_contact"(v_run_id, v_call, v_subject_id);
      when 'contact_method' then
        v_subject_type := 'contact_method';
        v_out := "better_supabase"."import_contact_method"(v_run_id, v_call, v_subject_id);
      when 'party_location' then
        v_subject_type := 'party_location';
        v_out := "better_supabase"."import_party_location"(v_run_id, v_call, v_subject_id);
      when 'party_bank_account' then
        v_subject_type := 'party_bank_account';
        v_out := "better_supabase"."import_party_bank_account"(v_run_id, v_call, v_subject_id);
      when 'activity' then
        v_subject_type := 'activity';
        v_out := "better_supabase"."import_activity"(v_run_id, v_call, v_subject_id);
      when 'deal' then
        v_subject_type := 'deal';
        v_out := "better_supabase"."import_deal"(v_run_id, v_call, v_subject_id);
      when 'quote' then
        v_subject_type := 'quote';
        v_out := "better_supabase"."import_quote"(v_run_id, v_call, v_subject_id);
      when 'invoice' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_invoice"(v_run_id, v_call, v_subject_id);
      when 'credit_note' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_credit_note"(v_run_id, v_call, v_subject_id);
      when 'open_item' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_open_item"(v_run_id, v_call, v_subject_id);
      when 'invoice_allocation' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_allocation"(v_run_id, v_call, v_subject_id);
      when 'meter_reading' then
        v_subject_type := 'meter_reading';
        v_out := "better_supabase"."import_meter_reading"(v_run_id, v_call, v_subject_id);
      when 'due_check' then
        v_subject_type := 'due_check';
        v_out := "better_supabase"."import_due_check"(v_run_id, v_call, v_subject_id);
      when 'asset' then
        v_subject_type := 'asset';
        v_out := "better_supabase"."import_asset"(v_run_id, v_call, v_subject_id);
      when 'asset_identifier' then
        v_subject_type := 'asset_identifier';
        v_out := "better_supabase"."import_asset_identifier"(v_run_id, v_call, v_subject_id);
      when 'accounting_account' then
        v_subject_type := 'accounting_account';
        v_out := "better_supabase"."import_accounting_account"(v_run_id, v_call, v_subject_id);
      when 'accounting_journal' then
        v_subject_type := 'accounting_journal';
        v_out := "better_supabase"."import_accounting_journal"(v_run_id, v_call, v_subject_id);
      when 'accounting_entry' then
        v_subject_type := 'accounting_entry';
        v_out := "better_supabase"."import_accounting_entry"(v_run_id, v_call, v_subject_id);
      when 'accounting_opening_balance' then
        v_subject_type := 'accounting_opening_balance';
        v_out := "better_supabase"."import_accounting_opening_balance"(v_run_id, v_call, v_subject_id);
      when 'tax_code' then
        v_subject_type := 'tax_code';
        v_out := "better_supabase"."import_tax_code"(v_run_id, v_call, v_subject_id);
      when 'tax_rate' then
        v_subject_type := 'tax_rate';
        v_out := "better_supabase"."import_tax_rate"(v_run_id, v_call, v_subject_id);
      when 'document_template' then
        v_subject_type := 'document_template';
        v_out := "better_supabase"."import_document_template"(v_run_id, v_call, v_subject_id);
      when 'document_text_block' then
        v_subject_type := 'document_text_block';
        v_out := "better_supabase"."import_document_text_block"(v_run_id, v_call, v_subject_id);
      else
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
    end case;

            v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
          end if;
      end if;
        else
          begin
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        case v_entity
        when 'pipeline' then
          v_natural := "better_supabase"."pipeline_id"(v_run."tenant_id", v_item);
        when 'party_bank_account' then
          v_natural := "better_supabase"."party_bank_account_id"(v_run."tenant_id", v_item);
          else null;
        end case;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        case v_entity
        when 'organization_profile' then
          v_current := "better_supabase"."organization_profile_updated_at"(v_rec."subject_id");
        when 'supplier_item' then
          v_current := "better_supabase"."supplier_item_updated_at"(v_rec."subject_id");
        when 'product_identifier' then
          v_current := "better_supabase"."product_identifier_updated_at"(v_rec."subject_id");
        when 'discount_group' then
          v_current := "better_supabase"."discount_group_updated_at"(v_rec."subject_id");
        when 'discount_rule' then
          v_current := "better_supabase"."discount_rule_updated_at"(v_rec."subject_id");
        when 'product' then
          v_current := "better_supabase"."product_updated_at"(v_rec."subject_id");
        when 'product_category' then
          v_current := "better_supabase"."product_category_updated_at"(v_rec."subject_id");
        when 'stock_count' then
          v_current := "better_supabase"."stock_count_updated_at"(v_rec."subject_id");
        when 'stock_allocation' then
          v_current := "better_supabase"."stock_allocation_updated_at"(v_rec."subject_id");
        when 'stock_serial' then
          v_current := "better_supabase"."stock_serial_updated_at"(v_rec."subject_id");
        when 'order' then
          v_current := "better_supabase"."order_updated_at"(v_rec."subject_id");
        when 'pipeline' then
          v_current := "better_supabase"."pipeline_updated_at"(v_rec."subject_id");
        when 'pipeline_stage' then
          v_current := "better_supabase"."pipeline_stage_updated_at"(v_rec."subject_id");
        when 'payment_term' then
          v_current := "better_supabase"."payment_term_updated_at"(v_rec."subject_id");
        when 'document_delivery_preference' then
          v_current := "better_supabase"."document_delivery_preference_updated_at"(v_rec."subject_id");
        when 'party' then
          v_current := "better_supabase"."party_updated_at"(v_rec."subject_id");
        when 'party_contact' then
          v_current := "better_supabase"."party_contact_updated_at"(v_rec."subject_id");
        when 'contact_method' then
          v_current := "better_supabase"."contact_method_updated_at"(v_rec."subject_id");
        when 'party_location' then
          v_current := "better_supabase"."party_location_updated_at"(v_rec."subject_id");
        when 'party_bank_account' then
          v_current := "better_supabase"."party_bank_account_updated_at"(v_rec."subject_id");
        when 'activity' then
          v_current := "better_supabase"."activity_updated_at"(v_rec."subject_id");
        when 'deal' then
          v_current := "better_supabase"."deal_updated_at"(v_rec."subject_id");
        when 'quote' then
          v_current := "better_supabase"."quote_updated_at"(v_rec."subject_id");
        when 'invoice' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'credit_note' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'open_item' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'invoice_allocation' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'due_check' then
          v_current := "better_supabase"."due_check_updated_at"(v_rec."subject_id");
        when 'asset' then
          v_current := "better_supabase"."asset_updated_at"(v_rec."subject_id");
        when 'asset_identifier' then
          v_current := "better_supabase"."asset_identifier_updated_at"(v_rec."subject_id");
        when 'tax_code' then
          v_current := "better_supabase"."tax_code_updated_at"(v_rec."subject_id");
        when 'document_template' then
          v_current := "better_supabase"."document_template_updated_at"(v_rec."subject_id");
        when 'document_text_block' then
          v_current := "better_supabase"."document_text_block_updated_at"(v_rec."subject_id");
          else null;
        end case;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        v_resolved := coalesce((
    select jsonb_object_agg(ref.field, v_ref_map ->> (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field)))
    from (values ('supplier', 'supplier', 'supplier_item'), ('customer', 'customer', 'supplier_item'), ('tax', 'tax_code', 'product'), ('product', 'product', 'product_category'), ('category', 'category', 'product_category'), ('pipeline', 'pipeline', 'pipeline_stage'), ('billTo', 'party', 'party'), ('company', 'party', 'party_contact'), ('person', 'party', 'party_contact'), ('party', 'party', 'contact_method'), ('party', 'party', 'party_location'), ('party', 'party', 'party_bank_account'), ('deal', 'deal', 'activity'), ('person', 'party', 'activity'), ('company', 'party', 'activity'), ('company', 'party', 'deal'), ('person', 'party', 'deal'), ('pipeline', 'pipeline', 'deal'), ('stage', 'pipeline_stage', 'deal'), ('asset', 'asset', 'due_check'), ('asset', 'asset', 'asset_identifier')) as ref(field, entity, target)
    where ref.target = v_entity
      and v_item -> 'refs' ->> ref.field is not null
      and v_ref_map ? (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field))
  ), '{}'::jsonb);
  v_warnings := v_warnings || coalesce((
    select jsonb_agg(jsonb_build_object(
      'entity', v_entity,
      'key', v_item -> 'refs' ->> ref.field,
      'code', 'IMPORT_REF_MISSING',
      'message', 'missing ref ' || ref.field
    ))
    from (values ('supplier', 'supplier', 'supplier_item'), ('customer', 'customer', 'supplier_item'), ('tax', 'tax_code', 'product'), ('product', 'product', 'product_category'), ('category', 'category', 'product_category'), ('pipeline', 'pipeline', 'pipeline_stage'), ('billTo', 'party', 'party'), ('company', 'party', 'party_contact'), ('person', 'party', 'party_contact'), ('party', 'party', 'contact_method'), ('party', 'party', 'party_location'), ('party', 'party', 'party_bank_account'), ('deal', 'deal', 'activity'), ('person', 'party', 'activity'), ('company', 'party', 'activity'), ('company', 'party', 'deal'), ('person', 'party', 'deal'), ('pipeline', 'pipeline', 'deal'), ('stage', 'pipeline_stage', 'deal'), ('asset', 'asset', 'due_check'), ('asset', 'asset', 'asset_identifier')) as ref(field, entity, target)
    where ref.target = v_entity
      and v_item -> 'refs' ->> ref.field is not null
      and not (v_ref_map ? (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field)))
  ), '[]'::jsonb);
  v_call := v_call || jsonb_build_object('resolved', v_resolved);
        if v_entity = any (array['product', 'stock_count', 'stock_allocation', 'party']::text[]) then
            v_pending := v_pending || jsonb_build_object('subjectId', v_subject_id, 'found', v_found, 'key', v_key, 'scope', v_scope, 'hash', v_hash);
            v_calls := v_calls || (v_call || jsonb_build_object('subjectId', v_subject_id));
            v_pending_keys := v_pending_keys || jsonb_build_object(v_scope || chr(31) || v_key, true);
          else
            case v_entity
      when 'organization_profile' then
        v_subject_type := 'organization_profile';
        v_out := "better_supabase"."import_organization_profile"(v_run_id, v_call, v_subject_id);
      when 'attachment' then
        v_subject_type := 'attachment';
        v_out := "better_supabase"."import_attachment"(v_run_id, v_call, v_subject_id);
      when 'data_lifecycle_row' then
        v_subject_type := 'data_lifecycle_row';
        v_out := "better_supabase"."restore_data_row"(v_run_id, v_call, v_subject_id);
      when 'field_value' then
        v_subject_type := 'field_value';
        v_out := "better_supabase"."import_field_value"(v_run_id, v_call, v_subject_id);
      when 'supplier_item' then
        v_subject_type := 'supplier_item';
        v_out := "better_supabase"."import_supplier_item"(v_run_id, v_call, v_subject_id);
      when 'product_identifier' then
        v_subject_type := 'product_identifier';
        v_out := "better_supabase"."import_product_identifier"(v_run_id, v_call, v_subject_id);
      when 'discount_group' then
        v_subject_type := 'discount_group';
        v_out := "better_supabase"."import_discount_group"(v_run_id, v_call, v_subject_id);
      when 'discount_rule' then
        v_subject_type := 'discount_rule';
        v_out := "better_supabase"."import_discount_rule"(v_run_id, v_call, v_subject_id);
      when 'party_discount_group' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party_discount_group"(v_run_id, v_call, v_subject_id);
      when 'product' then
        v_subject_type := 'product';
        v_out := "better_supabase"."import_product"(v_run_id, v_call, v_subject_id);
      when 'product_category' then
        v_subject_type := 'product_category';
        v_out := "better_supabase"."import_product_category"(v_run_id, v_call, v_subject_id);
      when 'stock_count' then
        v_subject_type := 'stock_count';
        v_out := "better_supabase"."import_stock_count"(v_run_id, v_call, v_subject_id);
      when 'stock_allocation' then
        v_subject_type := 'stock_allocation';
        v_out := "better_supabase"."import_stock_allocation"(v_run_id, v_call, v_subject_id);
      when 'stock_serial' then
        v_subject_type := 'stock_serial';
        v_out := "better_supabase"."import_stock_serial"(v_run_id, v_call, v_subject_id);
      when 'order' then
        v_subject_type := 'order';
        v_out := "better_supabase"."import_order"(v_run_id, v_call, v_subject_id);
      when 'pipeline' then
        v_subject_type := 'pipeline';
        v_out := "better_supabase"."import_pipeline"(v_run_id, v_call, v_subject_id);
      when 'pipeline_stage' then
        v_subject_type := 'pipeline_stage';
        v_out := "better_supabase"."import_pipeline_stage"(v_run_id, v_call, v_subject_id);
      when 'payment_term' then
        v_subject_type := 'payment_term';
        v_out := "better_supabase"."import_payment_term"(v_run_id, v_call, v_subject_id);
      when 'document_delivery_preference' then
        v_subject_type := 'document_delivery_preference';
        v_out := "better_supabase"."import_document_delivery_preference"(v_run_id, v_call, v_subject_id);
      when 'party' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party"(v_run_id, v_call, v_subject_id);
      when 'party_contact' then
        v_subject_type := 'party_contact';
        v_out := "better_supabase"."import_party_contact"(v_run_id, v_call, v_subject_id);
      when 'contact_method' then
        v_subject_type := 'contact_method';
        v_out := "better_supabase"."import_contact_method"(v_run_id, v_call, v_subject_id);
      when 'party_location' then
        v_subject_type := 'party_location';
        v_out := "better_supabase"."import_party_location"(v_run_id, v_call, v_subject_id);
      when 'party_bank_account' then
        v_subject_type := 'party_bank_account';
        v_out := "better_supabase"."import_party_bank_account"(v_run_id, v_call, v_subject_id);
      when 'activity' then
        v_subject_type := 'activity';
        v_out := "better_supabase"."import_activity"(v_run_id, v_call, v_subject_id);
      when 'deal' then
        v_subject_type := 'deal';
        v_out := "better_supabase"."import_deal"(v_run_id, v_call, v_subject_id);
      when 'quote' then
        v_subject_type := 'quote';
        v_out := "better_supabase"."import_quote"(v_run_id, v_call, v_subject_id);
      when 'invoice' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_invoice"(v_run_id, v_call, v_subject_id);
      when 'credit_note' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_credit_note"(v_run_id, v_call, v_subject_id);
      when 'open_item' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_open_item"(v_run_id, v_call, v_subject_id);
      when 'invoice_allocation' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_allocation"(v_run_id, v_call, v_subject_id);
      when 'meter_reading' then
        v_subject_type := 'meter_reading';
        v_out := "better_supabase"."import_meter_reading"(v_run_id, v_call, v_subject_id);
      when 'due_check' then
        v_subject_type := 'due_check';
        v_out := "better_supabase"."import_due_check"(v_run_id, v_call, v_subject_id);
      when 'asset' then
        v_subject_type := 'asset';
        v_out := "better_supabase"."import_asset"(v_run_id, v_call, v_subject_id);
      when 'asset_identifier' then
        v_subject_type := 'asset_identifier';
        v_out := "better_supabase"."import_asset_identifier"(v_run_id, v_call, v_subject_id);
      when 'accounting_account' then
        v_subject_type := 'accounting_account';
        v_out := "better_supabase"."import_accounting_account"(v_run_id, v_call, v_subject_id);
      when 'accounting_journal' then
        v_subject_type := 'accounting_journal';
        v_out := "better_supabase"."import_accounting_journal"(v_run_id, v_call, v_subject_id);
      when 'accounting_entry' then
        v_subject_type := 'accounting_entry';
        v_out := "better_supabase"."import_accounting_entry"(v_run_id, v_call, v_subject_id);
      when 'accounting_opening_balance' then
        v_subject_type := 'accounting_opening_balance';
        v_out := "better_supabase"."import_accounting_opening_balance"(v_run_id, v_call, v_subject_id);
      when 'tax_code' then
        v_subject_type := 'tax_code';
        v_out := "better_supabase"."import_tax_code"(v_run_id, v_call, v_subject_id);
      when 'tax_rate' then
        v_subject_type := 'tax_rate';
        v_out := "better_supabase"."import_tax_rate"(v_run_id, v_call, v_subject_id);
      when 'document_template' then
        v_subject_type := 'document_template';
        v_out := "better_supabase"."import_document_template"(v_run_id, v_call, v_subject_id);
      when 'document_text_block' then
        v_subject_type := 'document_text_block';
        v_out := "better_supabase"."import_document_text_block"(v_run_id, v_call, v_subject_id);
      else
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
    end case;

            v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
          end if;
      end if;
          exception when others then
            get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
            v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
            perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), v_message);
          end;
        end if;
      end loop;

      if cardinality(v_pending) > 0 then
          if not v_isolate then
            case v_entity
          when 'product' then
            v_subject_type := 'product';
            v_raw := "better_supabase"."import_product_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_count' then
            v_subject_type := 'stock_count';
            v_raw := "better_supabase"."import_stock_count_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_allocation' then
            v_subject_type := 'stock_allocation';
            v_raw := "better_supabase"."import_stock_allocation_batch"(v_run_id, to_jsonb(v_calls));
        when 'party' then
            v_subject_type := 'party';
            v_raw := "better_supabase"."import_party_batch"(v_run_id, to_jsonb(v_calls));
            else
              v_raw := null;
            end case;
            if jsonb_typeof(v_raw) is distinct from 'array' or jsonb_array_length(v_raw) <> cardinality(v_pending) then
              raise exception 'a batch target returns one result per item' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
            end if;
            v_results := array(select e.value from jsonb_array_elements(v_raw) e);
            for v_i in 1 .. cardinality(v_pending) loop
              v_p := v_pending[v_i];
              v_key := v_p ->> 'key';
              v_scope := v_p ->> 'scope';
              v_hash := v_p ->> 'hash';
              v_found := (v_p ->> 'found')::boolean;
              v_subject_id := v_p ->> 'subjectId';
              v_out := v_results[v_i];
              if jsonb_typeof(v_out) = 'object' and v_out ? 'error' then
                raise exception '%', coalesce(v_out -> 'error' ->> 'message', 'the import target refused the item')
                  using hint = coalesce(v_out -> 'error' ->> 'code', 'IMPORT_ITEM_INVALID');
              end if;
              v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
            end loop;
          else
            begin
              case v_entity
          when 'product' then
            v_subject_type := 'product';
            v_raw := "better_supabase"."import_product_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_count' then
            v_subject_type := 'stock_count';
            v_raw := "better_supabase"."import_stock_count_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_allocation' then
            v_subject_type := 'stock_allocation';
            v_raw := "better_supabase"."import_stock_allocation_batch"(v_run_id, to_jsonb(v_calls));
        when 'party' then
            v_subject_type := 'party';
            v_raw := "better_supabase"."import_party_batch"(v_run_id, to_jsonb(v_calls));
              else
                v_raw := null;
              end case;
              if jsonb_typeof(v_raw) is distinct from 'array' or jsonb_array_length(v_raw) <> cardinality(v_pending) then
                raise exception 'a batch target returns one result per item' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
              end if;
              v_results := array(select e.value from jsonb_array_elements(v_raw) e);
            exception when others then
              v_results := null;
            end;
            for v_i in 1 .. cardinality(v_pending) loop
              v_p := v_pending[v_i];
              v_key := v_p ->> 'key';
              v_scope := v_p ->> 'scope';
              v_hash := v_p ->> 'hash';
              v_found := (v_p ->> 'found')::boolean;
              v_subject_id := v_p ->> 'subjectId';
              begin
                if v_results is null then
                  v_call := v_calls[v_i];
                  case v_entity
      when 'organization_profile' then
        v_subject_type := 'organization_profile';
        v_out := "better_supabase"."import_organization_profile"(v_run_id, v_call, v_subject_id);
      when 'attachment' then
        v_subject_type := 'attachment';
        v_out := "better_supabase"."import_attachment"(v_run_id, v_call, v_subject_id);
      when 'data_lifecycle_row' then
        v_subject_type := 'data_lifecycle_row';
        v_out := "better_supabase"."restore_data_row"(v_run_id, v_call, v_subject_id);
      when 'field_value' then
        v_subject_type := 'field_value';
        v_out := "better_supabase"."import_field_value"(v_run_id, v_call, v_subject_id);
      when 'supplier_item' then
        v_subject_type := 'supplier_item';
        v_out := "better_supabase"."import_supplier_item"(v_run_id, v_call, v_subject_id);
      when 'product_identifier' then
        v_subject_type := 'product_identifier';
        v_out := "better_supabase"."import_product_identifier"(v_run_id, v_call, v_subject_id);
      when 'discount_group' then
        v_subject_type := 'discount_group';
        v_out := "better_supabase"."import_discount_group"(v_run_id, v_call, v_subject_id);
      when 'discount_rule' then
        v_subject_type := 'discount_rule';
        v_out := "better_supabase"."import_discount_rule"(v_run_id, v_call, v_subject_id);
      when 'party_discount_group' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party_discount_group"(v_run_id, v_call, v_subject_id);
      when 'product' then
        v_subject_type := 'product';
        v_out := "better_supabase"."import_product"(v_run_id, v_call, v_subject_id);
      when 'product_category' then
        v_subject_type := 'product_category';
        v_out := "better_supabase"."import_product_category"(v_run_id, v_call, v_subject_id);
      when 'stock_count' then
        v_subject_type := 'stock_count';
        v_out := "better_supabase"."import_stock_count"(v_run_id, v_call, v_subject_id);
      when 'stock_allocation' then
        v_subject_type := 'stock_allocation';
        v_out := "better_supabase"."import_stock_allocation"(v_run_id, v_call, v_subject_id);
      when 'stock_serial' then
        v_subject_type := 'stock_serial';
        v_out := "better_supabase"."import_stock_serial"(v_run_id, v_call, v_subject_id);
      when 'order' then
        v_subject_type := 'order';
        v_out := "better_supabase"."import_order"(v_run_id, v_call, v_subject_id);
      when 'pipeline' then
        v_subject_type := 'pipeline';
        v_out := "better_supabase"."import_pipeline"(v_run_id, v_call, v_subject_id);
      when 'pipeline_stage' then
        v_subject_type := 'pipeline_stage';
        v_out := "better_supabase"."import_pipeline_stage"(v_run_id, v_call, v_subject_id);
      when 'payment_term' then
        v_subject_type := 'payment_term';
        v_out := "better_supabase"."import_payment_term"(v_run_id, v_call, v_subject_id);
      when 'document_delivery_preference' then
        v_subject_type := 'document_delivery_preference';
        v_out := "better_supabase"."import_document_delivery_preference"(v_run_id, v_call, v_subject_id);
      when 'party' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party"(v_run_id, v_call, v_subject_id);
      when 'party_contact' then
        v_subject_type := 'party_contact';
        v_out := "better_supabase"."import_party_contact"(v_run_id, v_call, v_subject_id);
      when 'contact_method' then
        v_subject_type := 'contact_method';
        v_out := "better_supabase"."import_contact_method"(v_run_id, v_call, v_subject_id);
      when 'party_location' then
        v_subject_type := 'party_location';
        v_out := "better_supabase"."import_party_location"(v_run_id, v_call, v_subject_id);
      when 'party_bank_account' then
        v_subject_type := 'party_bank_account';
        v_out := "better_supabase"."import_party_bank_account"(v_run_id, v_call, v_subject_id);
      when 'activity' then
        v_subject_type := 'activity';
        v_out := "better_supabase"."import_activity"(v_run_id, v_call, v_subject_id);
      when 'deal' then
        v_subject_type := 'deal';
        v_out := "better_supabase"."import_deal"(v_run_id, v_call, v_subject_id);
      when 'quote' then
        v_subject_type := 'quote';
        v_out := "better_supabase"."import_quote"(v_run_id, v_call, v_subject_id);
      when 'invoice' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_invoice"(v_run_id, v_call, v_subject_id);
      when 'credit_note' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_credit_note"(v_run_id, v_call, v_subject_id);
      when 'open_item' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_open_item"(v_run_id, v_call, v_subject_id);
      when 'invoice_allocation' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_allocation"(v_run_id, v_call, v_subject_id);
      when 'meter_reading' then
        v_subject_type := 'meter_reading';
        v_out := "better_supabase"."import_meter_reading"(v_run_id, v_call, v_subject_id);
      when 'due_check' then
        v_subject_type := 'due_check';
        v_out := "better_supabase"."import_due_check"(v_run_id, v_call, v_subject_id);
      when 'asset' then
        v_subject_type := 'asset';
        v_out := "better_supabase"."import_asset"(v_run_id, v_call, v_subject_id);
      when 'asset_identifier' then
        v_subject_type := 'asset_identifier';
        v_out := "better_supabase"."import_asset_identifier"(v_run_id, v_call, v_subject_id);
      when 'accounting_account' then
        v_subject_type := 'accounting_account';
        v_out := "better_supabase"."import_accounting_account"(v_run_id, v_call, v_subject_id);
      when 'accounting_journal' then
        v_subject_type := 'accounting_journal';
        v_out := "better_supabase"."import_accounting_journal"(v_run_id, v_call, v_subject_id);
      when 'accounting_entry' then
        v_subject_type := 'accounting_entry';
        v_out := "better_supabase"."import_accounting_entry"(v_run_id, v_call, v_subject_id);
      when 'accounting_opening_balance' then
        v_subject_type := 'accounting_opening_balance';
        v_out := "better_supabase"."import_accounting_opening_balance"(v_run_id, v_call, v_subject_id);
      when 'tax_code' then
        v_subject_type := 'tax_code';
        v_out := "better_supabase"."import_tax_code"(v_run_id, v_call, v_subject_id);
      when 'tax_rate' then
        v_subject_type := 'tax_rate';
        v_out := "better_supabase"."import_tax_rate"(v_run_id, v_call, v_subject_id);
      when 'document_template' then
        v_subject_type := 'document_template';
        v_out := "better_supabase"."import_document_template"(v_run_id, v_call, v_subject_id);
      when 'document_text_block' then
        v_subject_type := 'document_text_block';
        v_out := "better_supabase"."import_document_text_block"(v_run_id, v_call, v_subject_id);
      else
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
    end case;
                else
                  v_out := v_results[v_i];
                  if jsonb_typeof(v_out) = 'object' and v_out ? 'error' then
                    raise exception '%', coalesce(v_out -> 'error' ->> 'message', 'the import target refused the item')
                      using hint = coalesce(v_out -> 'error' ->> 'code', 'IMPORT_ITEM_INVALID');
                  end if;
                end if;
                v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
              exception when others then
                get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
                v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
              end;
            end loop;
          end if;
          v_pending := '{}';
          v_calls := '{}';
          v_pending_keys := '{}'::jsonb;
        end if;

      if cardinality(v_clear_keys) > 0 then
        update "better_supabase".import_run_issues i
        set "resolved_at" = now()
        where i."tenant_id" = v_run."tenant_id"
          and i."source" = v_run."source"
          and i."entity" = v_entity
          and i."key" = any (v_clear_keys)
          and i."resolved_at" is null;
      end if;

      exit;
    exception when others then
      if v_isolate then
        raise;
      end if;
      v_isolate := true;
    end;
  end loop;

  perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_warnings);

  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'unchanged', v_unchanged, 'conflicted', v_conflicted, 'errors', v_errors) || case when jsonb_array_length(v_conflict_keys) > 0 then jsonb_build_object('conflictKeys', v_conflict_keys) else '{}'::jsonb end || case when jsonb_array_length(v_diff) > 0 then jsonb_build_object('diff', v_diff) else '{}'::jsonb end || case when jsonb_array_length(v_warnings) > 0 then jsonb_build_object('warnings', v_warnings) else '{}'::jsonb end;
end;
$$;
revoke execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) to service_role;

-- Turns import mode on for the rest of the transaction (ADR 0141): the outbox
-- applies the imports.events policy, the audit log tags entries as
-- integration with the correlation id import:<run> (imports.audit decides rows
-- or one summary per entity) and ctx.importing() guards skip their side
-- effects. The setting is transaction-local and better_supabase.import_run()
-- only reports it to the service role, so no user session can turn it on.
create or replace function "better_supabase"."begin_import_session"(run uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can begin an import session' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  select r."status"::text into v_status from "better_supabase"."import_runs" r where r."id" = begin_import_session.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_status <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  perform set_config('better_supabase.import_run', begin_import_session.run::text, true);
  perform set_config('better_supabase.correlation_id', 'import:' || begin_import_session.run::text, true);
  perform set_config('better_supabase.import_events', '{}', true);
  perform set_config('better_supabase.import_audit', 'rows', true);
  return begin_import_session.run;
end;
$$;
revoke execute on function "better_supabase"."begin_import_session"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."begin_import_session"(uuid) to service_role;

-- The single write path of an import (service role). It begins the import
-- session for its writes and restores the caller's settings afterwards. A dry
-- run writes inside a subtransaction it rolls back, then keeps the counts.
create or replace function "better_supabase"."import_upsert_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_upsert_batch.run;
  v_entity text := import_upsert_batch.entity;
  v_run "better_supabase"."import_runs";
  v_result jsonb;
  v_row jsonb;
  v_name text;
  v_previous jsonb := '{}'::jsonb;
  v_before jsonb;
  v_keys jsonb := '[]'::jsonb;
  -- process_import_dry_run holds every batch of a dry run in one transaction
  -- and records the keys, issues and counts itself after its rollback.
  v_hold boolean := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '') = import_upsert_batch.run::text;
begin
  -- No row lock here: two batches of one run write at the same time, and the
  -- counts update at the end is the only statement that locks the run row.
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  v_hold := v_hold and v_run."dry_run";
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? v_entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = v_run_id
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    raise exception 'an earlier import wave still has open chunks' using errcode = '55000', hint = 'IMPORT_DEPENDENCY_OPEN';
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    v_previous := v_previous || jsonb_build_object(v_name, coalesce(current_setting(v_name, true), ''));
  end loop;
  perform "better_supabase"."begin_import_session"(v_run_id);
  perform set_config('better_supabase.search_deferred', 'on', true);

  if v_hold then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
    v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
    v_result := v_result || jsonb_build_object('keys', v_keys);
  elsif v_run."dry_run" then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    begin
      v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
      v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
      raise exception 'dry run' using errcode = 'BSDRY';
    exception when sqlstate 'BSDRY' then
      null;
    end;
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);
  else
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
  end if;
  if not v_hold then

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    perform set_config(v_name, v_previous ->> v_name, true);
  end loop;

  if not v_hold then
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
  end if;
  return v_result || jsonb_build_object('dryRun', v_run."dry_run");
end;
$$;
revoke execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) to service_role;

-- Bulk external key to subject. keys is an array of text, or of { key, scope,
-- role }; a scope that aliases another resolves through it.
create or replace function "better_supabase"."import_resolve"(run uuid, entity text, keys jsonb)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = import_resolve.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if jsonb_typeof(import_resolve.keys) <> 'array' then
    raise exception 'keys must be an array' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('key', q.key, 'scope', q.scope, 'role', q.role, 'subjectType', m."subject_type", 'subjectId', m."subject_id") order by q.ord)
    from (
      select k.ord,
        case when jsonb_typeof(k.value) = 'string' then k.value #>> '{}' else k.value ->> 'key' end as key,
        case when jsonb_typeof(k.value) = 'string' then '' else coalesce(k.value ->> 'scope', '') end as scope,
        case when jsonb_typeof(k.value) = 'string' then 'primary' else coalesce(k.value ->> 'role', 'primary') end as role
      from jsonb_array_elements(import_resolve.keys) with ordinality k(value, ord)
    ) q
    join lateral (
      select d."subject_type" as "subject_type", d."subject_id" as "subject_id", 0 as preference
      from "better_supabase"."import_dry_run_keys" d
      where v_run."dry_run" and d."run_id" = import_resolve.run and d."entity" = import_resolve.entity
        and d."external_key" = q.key and d."scope" = q.scope and q.role = 'primary'
        and d."action" <> 'error' and d."subject_id" is not null
      union all
      (select x."subject_type", x."subject_id", 1
      from "better_supabase"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source"
        and x."entity" = import_resolve.entity and x."external_key" = q.key and x."role" = q.role
        and (x."scope" = q.scope or x."scope" in (
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = q.scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? import_resolve.entity)
        ))
      order by (x."scope" = q.scope) desc
      limit 1)
      order by 3
      limit 1
    ) m on true
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) to service_role;

-- Closes a run that wrote through import_upsert_batch. A full run marks the
-- records of its entities it didn't see, and never deletes them.
create or replace function "better_supabase"."finish_import_run"(run uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := finish_import_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_missing integer;
  v_total integer := 0;
  v_counts jsonb;
  v_outcome text := 'completed';
  v_expected integer;
  v_applied integer;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if exists (select 1 from "better_supabase"."import_chunks" c where c."run_id" = v_run_id and c."status" <> 'done') then
    raise exception 'the import has chunks that are not done' using errcode = 'PT409', hint = 'IMPORT_CHUNKS_OPEN';
  end if;
  v_counts := v_run."counts";

  if v_run."full" then
    for v_entity in select k.key from jsonb_object_keys(v_run."counts") k(key) loop
      select count(*)::integer into v_missing from "better_supabase"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
        and x."role" = 'primary' and x."last_run_id" <> v_run_id
        and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      if not v_run."dry_run" then
        update "better_supabase"."import_records" x set "went_missing_at" = coalesce(x."went_missing_at", now())
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
          and x."last_run_id" <> v_run_id
          and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      end if;
      v_counts := jsonb_set(v_counts, array[v_entity, 'missing'], to_jsonb(v_missing));
    end loop;
  end if;

  if v_run."plan" is not null and jsonb_typeof(v_run."plan") = 'object' then
    -- The plan's entity counts; waves and unordered are its other keys.
    for v_entity in select k.key from jsonb_each(v_run."plan") k where jsonb_typeof(k.value) = 'number' loop
      v_expected := coalesce((v_run."plan" ->> v_entity)::integer, 0);
      v_applied := coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'unchanged')::integer, 0);
      if v_applied < v_expected then
        v_outcome := 'incomplete';
        v_counts := jsonb_set(coalesce(v_counts, '{}'::jsonb), array[v_entity, 'missing'], to_jsonb(v_expected - v_applied), true);
      end if;
    end loop;
  end if;
  if v_outcome = 'completed' and (
    jsonb_array_length(coalesce(v_run."errors", '[]'::jsonb)) > 0
    or exists (
      select 1 from jsonb_each(coalesce(v_counts, '{}'::jsonb)) v_entity_counts(key, value)
      where coalesce((v_entity_counts.value ->> 'conflicted')::integer, 0) > 0
    )
  ) then
    v_outcome := 'completed_with_issues';
  end if;

  update "better_supabase"."import_runs" r set "status" = 'completed', "outcome" = v_outcome, "finished_at" = now(), "counts" = v_counts
  where r."id" = v_run_id;

  if not v_run."dry_run" then
    for v_entity in select k.key from jsonb_object_keys(v_counts) k(key) loop
      v_total := v_total + coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0) + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0);
      perform "better_supabase".emit_event(
    'import.entity_completed',
    jsonb_build_object('organizationId', v_run."tenant_id", 'id', v_run_id, 'entity', v_entity, 'counts', v_counts -> v_entity),
    'imports/' || v_run_id::text,
    (v_run."tenant_id")::text,
    null,
    'better-supabase/imports'
  );
    end loop;
    perform "better_supabase".emit_event(
    'import.completed',
    jsonb_build_object('organizationId', v_run."tenant_id", 'id', v_run_id, 'count', v_total),
    'imports/' || v_run_id::text,
    (v_run."tenant_id")::text,
    null,
    'better-supabase/imports'
  );
  else
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = v_run_id;
  end if;
  perform "better_supabase"."search_refresh_run"(v_run_id);
  return v_counts;
end;
$$;
revoke execute on function "better_supabase"."finish_import_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import_run"(uuid) to service_role;

create or replace function "better_supabase"."heartbeat_import_run"(run uuid, seconds integer default 30)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_until timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can heartbeat an import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_runs" r set "heartbeat_at" = now(), "lease_expires_at" = now() + make_interval(secs => greatest(heartbeat_import_run.seconds, 1))
  where r."id" = heartbeat_import_run.run and r."status" = 'running'
  returning r."lease_expires_at" into v_until;
  if v_until is null then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  return v_until;
end;
$$;
revoke execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) to service_role;

create or replace function "better_supabase"."import_ensure_ref"(tenant uuid, kind text, key text, defaults jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_created boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can ensure an import ref' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if import_ensure_ref.kind is null or import_ensure_ref.key is null or import_ensure_ref.key = '' then
    raise exception 'a ref needs a kind and a key' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select r."id" into v_id from "better_supabase".import_refs r
  where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
  if v_id is null then
    insert into "better_supabase".import_refs ("tenant_id", "kind", "key", "payload")
    values (import_ensure_ref.tenant, import_ensure_ref.kind, import_ensure_ref.key, coalesce(import_ensure_ref.defaults, '{}'::jsonb))
    on conflict ("tenant_id", "kind", "key") do nothing
    returning "id" into v_id;
    v_created := v_id is not null;
    if v_id is null then
      select r."id" into v_id from "better_supabase".import_refs r
      where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
    end if;
  end if;
  return jsonb_build_object(
    'id', v_id,
    'created', v_created,
    'warnings', case when v_created then jsonb_build_array(jsonb_build_object('code', 'IMPORT_REF_CREATED', 'kind', import_ensure_ref.kind, 'key', import_ensure_ref.key)) else '[]'::jsonb end
  );
end;
$$;
revoke execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) to service_role;

create or replace function "better_supabase"."import_entities"()
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select array['organization_profile', 'attachment', 'data_lifecycle_row', 'field_value', 'supplier_item', 'product_identifier', 'discount_group', 'discount_rule', 'party_discount_group', 'product', 'product_category', 'stock_count', 'stock_allocation', 'stock_serial', 'order', 'pipeline', 'pipeline_stage', 'payment_term', 'document_delivery_preference', 'party', 'party_contact', 'contact_method', 'party_location', 'party_bank_account', 'activity', 'deal', 'quote', 'invoice', 'credit_note', 'open_item', 'invoice_allocation', 'meter_reading', 'due_check', 'asset', 'asset_identifier', 'accounting_account', 'accounting_journal', 'accounting_entry', 'accounting_opening_balance', 'tax_code', 'tax_rate', 'document_template', 'document_text_block']::text[] $$;
revoke execute on function "better_supabase"."import_entities"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_entities"() to service_role;


create or replace function "better_supabase"."rebase_import_records"(tenant uuid, source text, entities text[] default null, keys text[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can rebase import records' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_records" x
  set "subject_imported_updated_at" = coalesce((case x."entity" when 'organization_profile' then "better_supabase"."organization_profile_updated_at"(x."subject_id") when 'supplier_item' then "better_supabase"."supplier_item_updated_at"(x."subject_id") when 'product_identifier' then "better_supabase"."product_identifier_updated_at"(x."subject_id") when 'discount_group' then "better_supabase"."discount_group_updated_at"(x."subject_id") when 'discount_rule' then "better_supabase"."discount_rule_updated_at"(x."subject_id") when 'product' then "better_supabase"."product_updated_at"(x."subject_id") when 'product_category' then "better_supabase"."product_category_updated_at"(x."subject_id") when 'stock_count' then "better_supabase"."stock_count_updated_at"(x."subject_id") when 'stock_allocation' then "better_supabase"."stock_allocation_updated_at"(x."subject_id") when 'stock_serial' then "better_supabase"."stock_serial_updated_at"(x."subject_id") when 'order' then "better_supabase"."order_updated_at"(x."subject_id") when 'pipeline' then "better_supabase"."pipeline_updated_at"(x."subject_id") when 'pipeline_stage' then "better_supabase"."pipeline_stage_updated_at"(x."subject_id") when 'payment_term' then "better_supabase"."payment_term_updated_at"(x."subject_id") when 'document_delivery_preference' then "better_supabase"."document_delivery_preference_updated_at"(x."subject_id") when 'party' then "better_supabase"."party_updated_at"(x."subject_id") when 'party_contact' then "better_supabase"."party_contact_updated_at"(x."subject_id") when 'contact_method' then "better_supabase"."contact_method_updated_at"(x."subject_id") when 'party_location' then "better_supabase"."party_location_updated_at"(x."subject_id") when 'party_bank_account' then "better_supabase"."party_bank_account_updated_at"(x."subject_id") when 'activity' then "better_supabase"."activity_updated_at"(x."subject_id") when 'deal' then "better_supabase"."deal_updated_at"(x."subject_id") when 'quote' then "better_supabase"."quote_updated_at"(x."subject_id") when 'invoice' then "better_supabase"."invoice_updated_at"(x."subject_id") when 'credit_note' then "better_supabase"."invoice_updated_at"(x."subject_id") when 'open_item' then "better_supabase"."invoice_updated_at"(x."subject_id") when 'invoice_allocation' then "better_supabase"."invoice_updated_at"(x."subject_id") when 'due_check' then "better_supabase"."due_check_updated_at"(x."subject_id") when 'asset' then "better_supabase"."asset_updated_at"(x."subject_id") when 'asset_identifier' then "better_supabase"."asset_identifier_updated_at"(x."subject_id") when 'tax_code' then "better_supabase"."tax_code_updated_at"(x."subject_id") when 'document_template' then "better_supabase"."document_template_updated_at"(x."subject_id") when 'document_text_block' then "better_supabase"."document_text_block_updated_at"(x."subject_id") else null end), x."subject_imported_updated_at"),
      "owned_hash" = coalesce((null), x."owned_hash")
  where x."tenant_id" = rebase_import_records.tenant
    and x."source" = rebase_import_records.source
    and (rebase_import_records.entities is null or x."entity" = any (rebase_import_records.entities))
    and (rebase_import_records.keys is null or x."external_key" = any (rebase_import_records.keys));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) to service_role;


-- Queues one job per chunk of an entity's items, so a worker writes a large
-- import in batches; the dedupe key makes a retry harmless.
create or replace function "better_supabase"."enqueue_import_chunks"(run uuid, entity text, chunks integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_chunk integer;
  v_failed integer[];
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = enqueue_import_chunks.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if enqueue_import_chunks.chunks is null or enqueue_import_chunks.chunks < 1 then
    raise exception 'chunks must be at least 1' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select coalesce(array_agg(x."chunk"), '{}') into v_failed from "better_supabase"."import_chunks" x
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed';
  -- A failed chunk that still has its items goes back to pending, with a new
  -- job, so a retry reaches it.
  update "better_supabase"."import_chunks" x set "status" = 'pending', "claimed_at" = null,
    "done_at" = null, "result" = null
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed' and x."items" is not null;
  for v_chunk in 0 .. enqueue_import_chunks.chunks - 1 loop
    if v_chunk = any (v_failed) then
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text || ':retry:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    else
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text, dedupe_running => false);
    end if;
  end loop;
  return enqueue_import_chunks.chunks;
end;
$$;
revoke execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) to service_role;

-- Stores the items of one chunk of an entity, ready for a worker. Storing a chunk
-- again before it is done replaces its items; a done chunk is left as it is and
-- the answer is false.
create or replace function "better_supabase"."store_import_chunk"(run uuid, entity text, chunk integer, items jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = store_import_chunk.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."staging_closed_at" is not null then
    raise exception 'the import''s staging is closed; no more chunks are taken' using errcode = 'PT409', hint = 'IMPORT_STAGING_CLOSED';
  end if;
  if store_import_chunk.chunk is null or store_import_chunk.chunk < 0 or jsonb_typeof(store_import_chunk.items) is distinct from 'array' then
    raise exception 'a chunk has a number from 0 and an array of items' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  insert into "better_supabase"."import_chunks" ("run_id", "tenant_id", "entity", "chunk", "items")
  values (store_import_chunk.run, v_run."tenant_id", store_import_chunk.entity, store_import_chunk.chunk, store_import_chunk.items)
  on conflict ("run_id", "entity", "chunk") do update
    set "items" = excluded."items", "status" = 'pending', "claimed_at" = null, "result" = null, "done_at" = null
    where "better_supabase"."import_chunks"."status" <> 'done';
  return found;
end;
$$;
revoke execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- Marks a chunk failed with the message a worker gives, so a run can report it
-- instead of retrying it forever. Storing the chunk again makes it pending. A done
-- chunk stays done and the answer is false. A final failure (the queue's last
-- attempt) also fails the run with the chunk's message.

create or replace function "better_supabase"."fail_import_chunk"(run uuid, entity text, chunk integer, message text, final boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_message text := left(coalesce(fail_import_chunk.message, ''), 500);
begin
  update "better_supabase"."import_chunks" x set "status" = 'failed', "done_at" = now(),
    "result" = jsonb_build_object('failed', true, 'message', v_message)
  where x."run_id" = fail_import_chunk.run and x."entity" = fail_import_chunk.entity
    and x."chunk" = fail_import_chunk.chunk and x."status" in ('pending', 'claimed', 'failed');
  if not found then
    return false;
  end if;
  if coalesce(fail_import_chunk.final, false) then
    update "better_supabase"."import_runs" r set "status" = 'failed', "outcome" = 'failed', "finished_at" = now(),
      "errors" = r."errors" || jsonb_build_array(jsonb_build_object(
        'entity', fail_import_chunk.entity, 'key', null, 'code', 'IMPORT_CHUNK_FAILED',
        'message', 'chunk ' || fail_import_chunk.chunk::text || ': ' || v_message))
    where r."id" = fail_import_chunk.run and r."status" in ('pending', 'running');
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) to service_role;

-- Takes a pending chunk, or one whose claim is older than lease seconds (a worker
-- that died), and returns { entity, chunk, items }. Null when the chunk is done,
-- missing or held by a live worker. Rows another worker holds are skipped, not waited for.
create or replace function "better_supabase"."claim_import_chunk"(run uuid, entity text, chunk integer, lease integer default 300)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_items jsonb;
begin
  with pick as (
    select x."run_id", x."entity", x."chunk"
    from "better_supabase"."import_chunks" x
    where x."run_id" = claim_import_chunk.run and x."entity" = claim_import_chunk.entity and x."chunk" = claim_import_chunk.chunk
      and x."items" is not null
      and (x."status" = 'pending' or (x."status" = 'claimed' and x."claimed_at" < now() - make_interval(secs => greatest(claim_import_chunk.lease, 1))))
    for update skip locked
  )
  update "better_supabase"."import_chunks" x set "status" = 'claimed', "claimed_at" = now()
  from pick
  where x."run_id" = pick."run_id" and x."entity" = pick."entity" and x."chunk" = pick."chunk"
  returning x."items" into v_items;
  if v_items is null then
    return null;
  end if;
  return jsonb_build_object('entity', claim_import_chunk.entity, 'chunk', claim_import_chunk.chunk, 'items', v_items);
end;
$$;
revoke execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) to service_role;

-- Marks a claimed chunk done and keeps what its batch answered. Its items are
-- written, so they are dropped.
create or replace function "better_supabase"."complete_import_chunk"(run uuid, entity text, chunk integer, result jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = complete_import_chunk.result, "items" = null
  where x."run_id" = complete_import_chunk.run and x."entity" = complete_import_chunk.entity
    and x."chunk" = complete_import_chunk.chunk and x."status" = 'claimed';
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- One worker step: claim the chunk, write it with import_upsert_batch and mark it
-- done, in one transaction, so a failure leaves the chunk pending for the next try.
-- A chunk that is done answers what its batch answered; one that is missing or
-- held by another worker, or of a run that is not running, answers { skipped: true };
-- one marked failed answers { failed: true, message }. A chunk whose earlier wave
-- is still open is queued again with a delay and answers { waiting: true }.
create or replace function "better_supabase"."process_import_chunk"(run uuid, entity text, chunk integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_done jsonb;
  v_claim jsonb;
  v_result jsonb;
begin
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'done';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('done', true);
  end if;
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'failed';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('failed', true);
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = process_import_chunk.run;
  if not found or v_run."status" <> 'running' then
    return jsonb_build_object('skipped', true);
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? process_import_chunk.entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = process_import_chunk.run
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', process_import_chunk.run, 'entity', process_import_chunk.entity, 'chunk', process_import_chunk.chunk), delay => 10, dedupe_key => process_import_chunk.run::text || ':' || process_import_chunk.entity || ':' || process_import_chunk.chunk::text || ':wait:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    return jsonb_build_object('waiting', true);
  end if;
  v_claim := "better_supabase"."claim_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk);
  if v_claim is null then
    return jsonb_build_object('skipped', true);
  end if;
  v_result := "better_supabase"."import_upsert_batch"(process_import_chunk.run, process_import_chunk.entity, v_claim -> 'items');
  perform "better_supabase"."complete_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk, v_result);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) to service_role;

-- How many chunks of a run are pending, claimed and done, so a caller knows when to
-- finish the run.
create or replace function "better_supabase"."import_chunk_progress"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'pending', count(*) filter (where x."status" = 'pending'),
    'claimed', count(*) filter (where x."status" = 'claimed'),
    'done', count(*) filter (where x."status" = 'done'),
    'failed', count(*) filter (where x."status" = 'failed'),
    'stagingClosed', exists (
      select 1 from "better_supabase"."import_runs" r
      where r."id" = import_chunk_progress.run and r."staging_closed_at" is not null)
  )
  from "better_supabase"."import_chunks" x
  where x."run_id" = import_chunk_progress.run
$$;
revoke execute on function "better_supabase"."import_chunk_progress"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_progress"(uuid) to service_role;

-- Marks that every chunk of a run is stored: store_import_chunk refuses new
-- ones with IMPORT_STAGING_CLOSED, and with chunks.requireClosedStaging
-- finish_import_run waits for it. Closing again keeps the first time; a run
-- that is not pending or running answers IMPORT_RUN_NOT_RUNNING.
create or replace function "better_supabase"."close_import_staging"(run uuid)
returns timestamptz
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = close_import_staging.run for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "staging_closed_at" = coalesce(r."staging_closed_at", now())
  where r."id" = close_import_staging.run
  returning r."staging_closed_at" into v_run."staging_closed_at";
  return v_run."staging_closed_at";
end;
$$;
revoke execute on function "better_supabase"."close_import_staging"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."close_import_staging"(uuid) to service_role;

-- Writes every pending chunk of a dry run in one transaction and rolls it back
-- at the end, so a later entity resolves the rows an earlier one would create
-- (ADR 1294). Store all chunks first; the call is as long as the whole import.
-- It locks the run and its chunks for the whole call, so a second call waits
-- and a queue worker's process_import_chunk skips them; don't also enqueue the
-- chunks of a dry run.
create or replace function "better_supabase"."process_import_dry_run"(run uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := process_import_dry_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_chunk record;
  v_result jsonb;
  v_keys jsonb;
  v_row jsonb;
  v_entry jsonb;
  v_found jsonb := '[]'::jsonb;
  v_message text;
  v_hint text;
  v_processed integer := 0;
  v_failed integer := 0;
  v_previous text := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '');
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not v_run."dry_run" then
    raise exception 'only a dry run writes its chunks in one rolled-back transaction' using errcode = '22023', hint = 'IMPORT_NOT_DRY_RUN';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;

  -- A chunk a worker claimed within the default lease is still being written
  -- in another transaction, so its rows would be missing here.
  if exists (
    select 1 from "better_supabase"."import_chunks" x
    where x."run_id" = v_run_id and x."status" = 'claimed'
      and x."claimed_at" >= now() - interval '300 seconds'
  ) then
    raise exception 'a worker holds a chunk of this dry run; process a dry run with process_import_dry_run only' using errcode = 'PT409', hint = 'IMPORT_DRY_RUN_BUSY';
  end if;
  -- Locked outside the rolled-back block, so the locks outlive its rollback.
  perform 1 from "better_supabase"."import_chunks" x
  where x."run_id" = v_run_id and x."status" in ('pending', 'claimed') and x."items" is not null
  for update;

  perform set_config('better_supabase.import_dry_run_hold', v_run_id::text, true);
  begin
    for v_chunk in
      select x."entity" as entity, x."chunk" as chunk
      from "better_supabase"."import_chunks" x
      left join lateral (
        select w.n from jsonb_array_elements(case when jsonb_typeof(v_run."plan" -> 'waves') = 'array' then v_run."plan" -> 'waves' else '[]'::jsonb end) with ordinality as w(wave, n)
        where w.wave ? x."entity"
        limit 1
      ) wave on true
      left join lateral (
        select min(o."created_at") as first_at from "better_supabase"."import_chunks" o
        where o."run_id" = v_run_id and o."entity" = x."entity"
      ) staged on true
      where x."run_id" = v_run_id and x."status" = 'pending' and x."items" is not null
      order by wave.n nulls last, staged.first_at, x."entity", x."chunk"
    loop
      begin
        v_result := "better_supabase"."process_import_chunk"(v_run_id, v_chunk.entity, v_chunk.chunk);
        v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'result', v_result));
      exception when others then
        get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
        -- A chunk whose earlier wave failed stays pending.
        if v_hint is distinct from 'IMPORT_DEPENDENCY_OPEN' then
          v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'failed', true, 'message', v_message));
        end if;
      end;
    end loop;
    raise exception 'dry run' using errcode = 'BSDRY';
  exception when sqlstate 'BSDRY' then
    null;
  end;
  perform set_config('better_supabase.import_dry_run_hold', v_previous, true);

  for v_entry in select e.value from jsonb_array_elements(v_found) e loop
    v_entity := v_entry ->> 'entity';
    if coalesce((v_entry ->> 'failed')::boolean, false) then
      perform "better_supabase"."fail_import_chunk"(v_run_id, v_entity, (v_entry ->> 'chunk')::integer, v_entry ->> 'message');
      v_failed := v_failed + 1;
      continue;
    end if;
    v_result := v_entry -> 'result';
    if coalesce((v_result ->> 'skipped')::boolean, false) then
      continue;
    end if;
    v_keys := coalesce(v_result -> 'keys', '[]'::jsonb);
    v_result := v_result - 'keys';
    update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = v_result, "items" = null, "claimed_at" = null
    where x."run_id" = v_run_id and x."entity" = v_entity and x."chunk" = (v_entry ->> 'chunk')::integer
      and x."status" in ('pending', 'claimed');
    if not found then
      continue;
    end if;
    
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
    v_processed := v_processed + 1;
  end loop;

  return jsonb_build_object('processed', v_processed, 'failed', v_failed,
    'counts', (select r."counts" from "better_supabase"."import_runs" r where r."id" = v_run_id));
end;
$$;
revoke execute on function "better_supabase"."process_import_dry_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_dry_run"(uuid) to service_role;

-- The imports job of maintenance(): drops the items of chunks whose run ended
-- and of failed chunks older than keepFailedItems.
create or replace function "better_supabase"."import_chunk_maintenance"()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_canceled integer := 0;
  v_failed integer := 0;
  v_cleared integer;
  v_stale "better_supabase"."import_runs";
begin
  update "better_supabase"."import_chunks" x set "items" = null
  where x."items" is not null
    and (x."run_id" in (
        select r."id" from "better_supabase"."import_runs" r
        where r."status" in ('completed', 'canceled')
          or (r."status" = 'failed' and r."finished_at" < now() - interval '7 days'))
      or (x."status" = 'failed' and x."done_at" < now() - interval '7 days'));
  get diagnostics v_cleared = row_count;
  return jsonb_build_object('cleared', v_cleared, 'canceled', v_canceled, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."import_chunk_maintenance"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_maintenance"() to service_role;

-- Clears the content hash of the records of a source (and entity) that a run of
-- another mapper version last wrote, so the next import treats them as changed and
-- rewrites them through their target (a row a user changed since stays as it is, as
-- for any changed hash). Returns how many records it cleared.
create or replace function "better_supabase"."reapply_import_records"(tenant uuid, source text, mapper_version text, entity text default null)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  update "better_supabase"."import_records" x set "content_hash" = ''
  where x."tenant_id" = reapply_import_records.tenant and x."source" = reapply_import_records.source
    and (reapply_import_records.entity is null or x."entity" = reapply_import_records.entity)
    and x."content_hash" <> ''
    and (select r."mapper_version" from "better_supabase"."import_runs" r where r."id" = x."last_run_id") is distinct from reapply_import_records.mapper_version;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) to service_role;

-- The record map of a source as { entity, scope, key, role, hash, subjectType,
-- subjectId }, one object per record in key order, so a caller can compare what the
-- source sends with what was imported without reading the rows.
create or replace function "better_supabase"."export_import_hashes"(tenant uuid, source text, entity text default null)
returns setof jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('entity', x."entity", 'scope', x."scope", 'key', x."external_key", 'role', x."role",
    'hash', x."content_hash", 'subjectType', x."subject_type", 'subjectId', x."subject_id")
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes.tenant and x."source" = export_import_hashes.source
    and (export_import_hashes.entity is null or x."entity" = export_import_hashes.entity)
  order by x."entity", x."scope", x."external_key", x."role"
$$;
revoke execute on function "better_supabase"."export_import_hashes"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes"(uuid, text, text) to service_role;

-- Keyset-paginated record map of a source as typed columns, avoiding jsonb
-- construction and unbounded scans on large imports.
create or replace function "better_supabase"."export_import_hashes_page"(
  p_tenant_id uuid,
  p_source text,
  p_entity text default null,
  p_role text default null,
  p_after_entity text default null,
  p_after_scope text default null,
  p_after_key text default null,
  p_limit integer default 1000
)
returns table (
  entity text,
  scope text,
  external_key text,
  role text,
  content_hash text,
  subject_type text,
  subject_id text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    x."entity" as entity,
    x."scope" as scope,
    x."external_key" as external_key,
    x."role" as role,
    x."content_hash" as content_hash,
    x."subject_type" as subject_type,
    x."subject_id" as subject_id
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes_page.p_tenant_id
    and x."source" = export_import_hashes_page.p_source
    and (export_import_hashes_page.p_entity is null or x."entity" = export_import_hashes_page.p_entity)
    and (export_import_hashes_page.p_role is null or x."role" = export_import_hashes_page.p_role)
    and (
      export_import_hashes_page.p_after_entity is null
      or (x."entity", x."scope", x."external_key") > (
        export_import_hashes_page.p_after_entity,
        coalesce(export_import_hashes_page.p_after_scope, ''),
        coalesce(export_import_hashes_page.p_after_key, '')
      )
    )
  order by x."entity", x."scope", x."external_key", x."role"
  limit least(greatest(coalesce(export_import_hashes_page.p_limit, 1000), 1), 10000)
$$;
revoke execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."import_runs" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."import_records" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block-data imports
-- @bsb-hash sha256:b3b70731ac2580c40b791bbb3edbc34cb118577647dc2108cf4866a587c981b2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('imports', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block imports@4 managed
-- @bsb-hash sha256:7b50f105316ff4eb157550f6132ef030d911bf7477326e0ce3005f933687589e
-- Import runs and the external record map. import_upsert_batch writes items through the targets blocks and the app register, skips equal content, reports rows a user changed since the last import and marks missing keys on full runs. The dry run, parsing and mapping live in TypeScript.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
create table "app_private"."import_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source" text not null,
  "status" text not null default 'pending',
  "mapping" jsonb not null default '{}'::jsonb,
  "counts" jsonb not null default '{}'::jsonb,
  "errors" jsonb not null default '[]'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
alter table "app_private"."import_runs" add column "dry_run" boolean not null default false;
alter table "app_private"."import_runs" add column "diff" jsonb not null default '[]'::jsonb;
alter table "app_private"."import_runs" add column "full" boolean not null default false;
alter table "app_private"."import_runs" add column "input_checksum" text;
alter table "app_private"."import_runs" add column "correlation_id" text;
alter table "app_private"."import_runs" add column "mapper_version" text;
alter table "app_private"."import_runs" add column "scope_aliases" jsonb not null default '[]'::jsonb;
alter table "app_private"."import_runs" add column "started_at" timestamptz;
alter table "app_private"."import_runs" add column "finished_at" timestamptz;
alter table "app_private"."import_runs" add column "plan" jsonb;
alter table "app_private"."import_runs" add column "outcome" text;
alter table "app_private"."import_runs" add column "lease_expires_at" timestamptz;
alter table "app_private"."import_runs" add column "heartbeat_at" timestamptz;
alter table "app_private"."import_runs" add column "staging_closed_at" timestamptz;
alter table "app_private"."import_runs" add constraint "bsb_import_runs_status"
  check ("status" in ('pending', 'running', 'completed', 'failed', 'canceled'));
alter table "app_private"."import_runs" enable row level security;
revoke all on "app_private"."import_runs" from public, anon, authenticated;
grant select on "app_private"."import_runs" to authenticated;
grant all on "app_private"."import_runs" to service_role;
create index "import_runs_tenant_idx" on "app_private"."import_runs" ("tenant_id");
-- One pending or running run per organization and source.
create unique index "import_runs_active_idx" on "app_private"."import_runs" ("tenant_id", "source") where "status" in ('pending', 'running');

create table "app_private"."import_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source" text not null,
  "scope" text not null default '',
  "entity" text not null,
  "external_key" text not null,
  "role" text not null default 'primary',
  "subject_type" text not null,
  "subject_id" text not null,
  "content_hash" text not null,
  "first_run_id" uuid not null,
  "last_run_id" uuid not null,
  "subject_imported_updated_at" timestamptz,
  "source_updated_at" timestamptz,
  "owned_hash" text,
  "went_missing_at" timestamptz,
  constraint "import_records_key" unique ("tenant_id", "source", "scope", "entity", "external_key", "role")
);
create index "import_records_subject_idx" on "app_private"."import_records" ("tenant_id", "subject_type", "subject_id");
create index "import_records_export_hashes_idx" on "app_private"."import_records" ("tenant_id", "source", "role", "entity", "scope", "external_key");
alter table "app_private"."import_records" enable row level security;
revoke all on "app_private"."import_records" from public, anon, authenticated;
grant select on "app_private"."import_records" to authenticated;
grant all on "app_private"."import_records" to service_role;
create table "app_private".import_refs (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null,
  "key" text not null,
  "payload" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  constraint import_refs_key unique ("tenant_id", "kind", "key")
);
alter table "app_private".import_refs enable row level security;
revoke all on "app_private".import_refs from public, anon, authenticated;
grant all on "app_private".import_refs to service_role;

create table "app_private"."import_chunks" (
  "run_id" uuid not null references "app_private"."import_runs" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "entity" text not null,
  "chunk" integer not null,
  "items" jsonb,
  "status" text not null default 'pending',
  "result" jsonb,
  "claimed_at" timestamptz,
  "done_at" timestamptz,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "chunk")
);
-- A done chunk keeps its result and drops its items (ADR 1223).
alter table "app_private"."import_chunks" alter column "items" drop not null;
alter table "app_private"."import_chunks" add constraint "bsb_import_chunks_status"
  check ("status" in ('pending', 'claimed', 'done', 'failed'));
alter table "app_private"."import_chunks" enable row level security;
revoke all on "app_private"."import_chunks" from public, anon, authenticated;
grant all on "app_private"."import_chunks" to service_role;
create index "import_chunks_tenant_idx" on "app_private"."import_chunks" ("tenant_id");
create index "import_chunks_open_idx" on "app_private"."import_chunks" ("run_id", "entity") where "status" <> 'done';


create table "app_private".import_run_issues (
  "id" uuid primary key default gen_random_uuid(),
  "run_id" uuid not null,
  "tenant_id" uuid not null,
  "source" text not null,
  "entity" text not null,
  "key" text not null,
  "kind" text not null,
  "code" text not null,
  "message" text not null,
  "created_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  constraint bsb_import_run_issues_kind check ("kind" in ('conflict', 'error', 'warning'))
);
create index import_run_issues_tenant_idx
  on "app_private".import_run_issues ("tenant_id");
create index import_run_issues_open_idx
  on "app_private".import_run_issues ("tenant_id", "source", "entity", "key")
  where "resolved_at" is null;
create index import_run_issues_run_idx
  on "app_private".import_run_issues ("run_id", "entity", "created_at", "id");
create index import_run_issues_page_idx
  on "app_private".import_run_issues ("run_id", "created_at", "id");
alter table "app_private".import_run_issues enable row level security;
revoke all on "app_private".import_run_issues from public, anon, authenticated;
grant all on "app_private".import_run_issues to service_role;

create table "app_private"."import_dry_run_keys" (
  "run_id" uuid not null,
  "tenant_id" uuid not null,
  "entity" text not null,
  "scope" text not null default '',
  "external_key" text not null,
  "action" text not null,
  "subject_type" text,
  "subject_id" text,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "scope", "external_key"),
  constraint bsb_import_dry_run_keys_action check ("action" in ('create', 'update', 'unchanged', 'conflict', 'error'))
);
create index import_dry_run_keys_tenant_idx on "app_private"."import_dry_run_keys" ("tenant_id");
alter table "app_private"."import_dry_run_keys" enable row level security;
revoke all on "app_private"."import_dry_run_keys" from public, anon, authenticated;
grant all on "app_private"."import_dry_run_keys" to service_role;

create or replace function "app_private"."start_import_run"(tenant uuid, source text, options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_options jsonb := coalesce(start_import_run.options, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', start_import_run.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if start_import_run.source is null or start_import_run.source = '' then
    raise exception 'an import run needs a source' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if jsonb_typeof(coalesce(v_options -> 'scopeAliases', '[]'::jsonb)) <> 'array' then
    raise exception 'scopeAliases must be an array of { scope, of, entities }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    insert into "app_private"."import_runs" as r ("tenant_id", "source", "mapping", "dry_run", "full", "input_checksum", "correlation_id", "mapper_version", "scope_aliases", "plan", "lease_expires_at", "created_by")
    values (
      start_import_run.tenant,
      start_import_run.source,
      coalesce(v_options -> 'mapping', '{}'::jsonb),
      coalesce((v_options ->> 'dryRun')::boolean, false),
      coalesce((v_options ->> 'full')::boolean, false),
      v_options ->> 'inputChecksum',
      v_options ->> 'correlationId',
      nullif(v_options ->> 'mapperVersion', ''),
      coalesce(v_options -> 'scopeAliases', '[]'::jsonb),
      v_options -> 'plan',
      now() + interval '30 seconds',
      auth.uid()
    )
    returning r."id" into v_id;
  exception when unique_violation then
    raise exception 'an import of this source is already pending or running' using errcode = '55P03', hint = 'IMPORT_RUN_ACTIVE';
  end;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "app_private"."start_import_run"(uuid, text, jsonb) from public, anon;
grant execute on function "app_private"."start_import_run"(uuid, text, jsonb) to authenticated, service_role;

-- The first release's entry point: a run without options.
create or replace function "app_private"."start_import"(tenant uuid, source text, mapping jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select "app_private"."start_import_run"(start_import.tenant, start_import.source, jsonb_build_object('mapping', coalesce(start_import.mapping, '{}'::jsonb)));
$$;
revoke execute on function "app_private"."start_import"(uuid, text, jsonb) from public, anon;
grant execute on function "app_private"."start_import"(uuid, text, jsonb) to authenticated, service_role;
create or replace function "app_private"."get_import_run"(id uuid, include_details boolean default true)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "app_private"."import_runs";
begin
  select * into v_run from "app_private"."import_runs" r where r."id" = get_import_run.id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to read this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if coalesce(get_import_run.include_details, true) then
    return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', v_run."errors", 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "app_private".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "app_private"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
  end if;
  return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', '[]'::jsonb, 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "app_private".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', 0
    )
    from "app_private"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
end;
$$;
revoke execute on function "app_private"."get_import_run"(uuid, boolean) from public, anon;
grant execute on function "app_private"."get_import_run"(uuid, boolean) to authenticated, service_role;

-- Newest first. filters is { source, status (each a value or a list), sort,
-- direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749).
create or replace function "app_private"."list_import_runs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_import_runs.filters, '{}'::jsonb);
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
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('source', 'status') then
      raise exception 'facet is one of source, status' using errcode = '22023', hint = 'IMPORT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'source' then (r."source")::text when 'status' then (r."status")::text end) as v
      from "app_private"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
      select 1 from "app_private"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "app_private".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "app_private"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "app_private"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "app_private".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "app_private"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "app_private"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "app_private".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "app_private"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "app_private"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "app_private".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "app_private"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "app_private"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
revoke execute on function "app_private"."list_import_runs"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_import_runs"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."cancel_import_run"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "app_private"."import_runs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_run from "app_private"."import_runs" r where r."id" = cancel_import_run.id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to cancel this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'this import already finished' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "app_private"."import_runs" r set "status" = 'canceled', "finished_at" = now()
  where r."id" = cancel_import_run.id;

  if v_run."dry_run" then
    delete from "app_private"."import_chunks" x where x."run_id" = cancel_import_run.id;
    delete from "app_private".import_run_issues i where i."run_id" = cancel_import_run.id;
    delete from "app_private"."import_dry_run_keys" d where d."run_id" = cancel_import_run.id;
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."cancel_import_run"(uuid) from public, anon;
grant execute on function "app_private"."cancel_import_run"(uuid) to authenticated, service_role;

-- The run moves from pending to running before the first batch, so a run
-- that dies mid-way is visible as running rather than pending.
create or replace function "app_private"."mark_import_running"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "app_private"."import_runs" set "status" = 'running', "started_at" = now()
  where "id" = mark_import_running.id and "status" = 'pending';
  if not found then
    raise exception 'no pending import with this id' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."mark_import_running"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."mark_import_running"(uuid) to service_role;

-- Closes a run whose rows the caller wrote itself (`defineImport` without a
-- target); `finish_import_run` closes a run that used `import_upsert_batch`.
create or replace function "app_private"."finish_import"(id uuid, status text, count integer, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_source text;
begin
  update "app_private"."import_runs" set "status" = finish_import.status,
    "finished_at" = now(),
    "counts" = case when finish_import.status = 'completed' then jsonb_build_object("source", jsonb_build_object('inserted', finish_import.count, 'updated', 0, 'unchanged', 0, 'conflicted', 0, 'missing', 0)) else "counts" end,
    "errors" = case when finish_import.error is null then "errors" else "errors" || jsonb_build_array(jsonb_build_object('entity', "source", 'key', null, 'code', 'IMPORT_ITEM_INVALID', 'message', finish_import.error)) end
  where "id" = finish_import.id
  returning "tenant_id", "source" into v_tenant, v_source;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if finish_import.status = 'failed' then
    null;
  else
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."finish_import"(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function "app_private"."finish_import"(uuid, text, integer, text) to service_role;

create or replace function "app_private"."import_note_issue"(run uuid, entity text, key text, kind text, code text, message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "app_private"."import_runs" r where r."id" = import_note_issue.run;
  if v_tenant is null or import_note_issue.key is null or import_note_issue.key = '' then
    return;
  end if;
  insert into "app_private".import_run_issues ("run_id", "tenant_id", "source", "entity", "key", "kind", "code", "message")
  values (import_note_issue.run, v_tenant, v_source, import_note_issue.entity, import_note_issue.key, import_note_issue.kind, import_note_issue.code, import_note_issue.message);
end;
$$;

create or replace function "app_private"."import_note_warnings"(run uuid, entity text, warnings jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_warning jsonb;
begin
  if jsonb_typeof(import_note_warnings.warnings) is distinct from 'array' then
    return;
  end if;
  for v_warning in select value from jsonb_array_elements(import_note_warnings.warnings) loop
    perform "app_private"."import_note_issue"(
      import_note_warnings.run,
      import_note_warnings.entity,
      coalesce(v_warning ->> 'key', ''),
      'warning',
      coalesce(v_warning ->> 'code', 'IMPORT_WARNING'),
      coalesce(v_warning ->> 'message', '')
    );
  end loop;
end;
$$;
revoke execute on function "app_private"."import_note_issue"(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function "app_private"."import_note_warnings"(uuid, text, jsonb) from public, anon, authenticated;
-- process_import_dry_run (security invoker, service role) re-records a dry
-- run's issues after its rollback.
grant execute on function "app_private"."import_note_issue"(uuid, text, text, text, text, text) to service_role;
grant execute on function "app_private"."import_note_warnings"(uuid, text, jsonb) to service_role;

create or replace function "app_private"."import_clear_issues"(run uuid, entity text, key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "app_private"."import_runs" r where r."id" = import_clear_issues.run;
  if v_tenant is null then
    return;
  end if;
  update "app_private".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = v_tenant and i."source" = v_source
    and i."entity" = import_clear_issues.entity and i."key" = import_clear_issues.key
    and i."resolved_at" is null;
end;
$$;
revoke execute on function "app_private"."import_clear_issues"(uuid, text, text) from public, anon, authenticated;

-- Pages the issues of one run by keyset on (created_at, id): pass the previous page's next_cursor as
-- after; there is no offset (ADR 1357). The total counts at most 10,000 rows and is null on a
-- keyset page, so a caller keeps the one it read on the first page.

create or replace function "app_private"."list_import_issues"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_issues.row_limit, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_total integer;
  v_rows jsonb;
  v_next text;
  v_found integer;
begin
  select r."tenant_id" into v_tenant from "app_private"."import_runs" r where r."id" = list_import_issues.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import issues' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_issues.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  else
    select count(*) into v_total from (
      select 1 from "app_private".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
      limit 10001
    ) c;
  end if;
  select coalesce(jsonb_agg(to_jsonb(t) - 'id' - 'n' order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."kind", i."code", i."message", i."created_at", i."resolved_at"
      from "app_private".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object(
    'rows', v_rows,
    'total', case when v_total is null then null else least(v_total, 10000) end,
    'capped', coalesce(v_total > 10000, false),
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "app_private"."list_import_issues"(uuid, text, integer, text) from public, anon;
grant execute on function "app_private"."list_import_issues"(uuid, text, integer, text) to authenticated, service_role;

-- Every conflict of one run, paged by keyset on (created_at, id), where a batch's
-- conflictKeys stops at 100. Pass the previous page's next_cursor as after.
create or replace function "app_private"."list_import_conflicts"(run uuid, entity text default null, after text default null, row_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_conflicts.row_limit, 100), 1), 1000);
  v_after_at timestamptz;
  v_after_id uuid;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id" into v_tenant from "app_private"."import_runs" r where r."id" = list_import_conflicts.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import conflicts' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_conflicts.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('entity', t."entity", 'key', t."key", 'code', t."code", 'message', t."message", 'createdAt', t."created_at", 'resolvedAt', t."resolved_at") order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."code", i."message", i."created_at", i."resolved_at"
      from "app_private".import_run_issues i
      where i."run_id" = list_import_conflicts.run and i."kind" = 'conflict'
        and (list_import_conflicts.entity is null or i."entity" = list_import_conflicts.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object('rows', v_rows, 'next_cursor', case when v_found > v_limit then v_next else null end);
end;
$$;
revoke execute on function "app_private"."list_import_conflicts"(uuid, text, text, integer) from public, anon;
grant execute on function "app_private"."list_import_conflicts"(uuid, text, text, integer) to authenticated, service_role;

-- Counts and the changed fields of a dry run, paged by position in the diff: pass the previous
-- page's next_cursor as after; there is no offset (ADR 1357).

create or replace function "app_private"."list_import_diff"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_counts jsonb;
  v_diff jsonb;
  v_limit integer := least(greatest(coalesce(list_import_diff.row_limit, 50), 1), 200);
  v_after integer := 0;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id", r."counts", r."diff" into v_tenant, v_counts, v_diff from "app_private"."import_runs" r where r."id" = list_import_diff.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list the import diff' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_diff.after is not null then
    if list_import_diff.after !~ '^[0-9]{1,9}$' then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_after := list_import_diff.after::integer;
  end if;
  select coalesce(jsonb_agg(d.value order by d.ord) filter (where d.n <= v_limit), '[]'::jsonb),
    count(*),
    max(d.ord::text) filter (where d.n = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.value, p.ord, row_number() over (order by p.ord) as n
    from (
      select e.value, e.ord
      from jsonb_array_elements(coalesce(v_diff, '[]'::jsonb)) with ordinality e(value, ord)
      where e.ord > v_after
        and (list_import_diff.entity is null or e.value ->> 'entity' = list_import_diff.entity)
      order by e.ord
      limit v_limit + 1
    ) p
  ) d;
  return jsonb_build_object(
    'counts', case when list_import_diff.entity is null then v_counts else coalesce(v_counts -> list_import_diff.entity, '{}'::jsonb) end,
    'rows', v_rows,
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "app_private"."list_import_diff"(uuid, text, integer, text) from public, anon;
grant execute on function "app_private"."list_import_diff"(uuid, text, integer, text) to authenticated, service_role;

create or replace function "app_private"."resolve_import_conflict"(tenant uuid, source text, entity text, key text, action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_import_conflict.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to resolve an import conflict' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if resolve_import_conflict.action = 'keep' then
    update "app_private"."import_records" x set "subject_imported_updated_at" = now()
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  elsif resolve_import_conflict.action = 'overwrite' then
    update "app_private"."import_records" x set "subject_imported_updated_at" = null, "owned_hash" = null
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  else
    raise exception 'action must be keep or overwrite' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  update "app_private".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = resolve_import_conflict.tenant
    and i."source" = resolve_import_conflict.source
    and i."entity" = resolve_import_conflict.entity
    and i."key" = resolve_import_conflict.key
    and i."kind" = 'conflict'
    and i."resolved_at" is null;
  get diagnostics v_resolved = row_count;
  return jsonb_build_object('action', resolve_import_conflict.action, 'resolved', v_resolved);
end;
$$;
revoke execute on function "app_private"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "app_private"."resolve_import_conflict"(uuid, text, text, text, text) to service_role;
revoke execute on function "app_private"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon;
grant execute on function "app_private"."resolve_import_conflict"(uuid, text, text, text, text) to authenticated, service_role;

create or replace function "app_private"."import_integrity"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_checks jsonb := '[]'::jsonb;
  v_name text;
  v_severity text;
  v_count integer;
  v_ids jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', import_integrity.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to check this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  for v_name, v_severity, v_count, v_ids in
    select 'duplicate_keys', 'error', count(*)::integer, coalesce(jsonb_agg(sample), '[]'::jsonb) from (
      select min(d."id"::text) as sample from "app_private"."import_records" d
      where d."tenant_id" = import_integrity.tenant
        and (import_integrity.source is null or d."source" = import_integrity.source)
      group by d."entity", d."external_key"
      having count(distinct d."subject_id") > 1
    ) q
  loop
    v_checks := v_checks || jsonb_build_array(jsonb_build_object(
      'name', v_name, 'severity', v_severity, 'count', v_count, 'ids', coalesce(v_ids, '[]'::jsonb)));
  end loop;
  return jsonb_build_object('checks', v_checks);
end;
$$;
revoke execute on function "app_private"."import_integrity"(uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."import_integrity"(uuid, text) to service_role;
revoke execute on function "app_private"."import_integrity"(uuid, text) from public, anon;
grant execute on function "app_private"."import_integrity"(uuid, text) to authenticated, service_role;

create table "app_private".import_sources (
  "id" text primary key,
  "label_key" text not null,
  "description_key" text not null,
  "file_types" text[] not null default '{}',
  "entities" text[] not null default '{}',
  "docs_link" text
);
alter table "app_private".import_sources enable row level security;
revoke all on "app_private".import_sources from public, anon, authenticated;
grant all on "app_private".import_sources to service_role;

create or replace function "app_private"."register_import_source"(id text, label_key text, description_key text, file_types text[], entities text[], docs_link text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'not allowed to register an import source' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  insert into "app_private".import_sources ("id", "label_key", "description_key", "file_types", "entities", "docs_link")
  values (register_import_source.id, register_import_source.label_key, register_import_source.description_key,
    coalesce(register_import_source.file_types, '{}'), coalesce(register_import_source.entities, '{}'), register_import_source.docs_link)
  on conflict ("id") do update set
    "label_key" = excluded."label_key",
    "description_key" = excluded."description_key",
    "file_types" = excluded."file_types",
    "entities" = excluded."entities",
    "docs_link" = excluded."docs_link";
end;
$$;
revoke execute on function "app_private"."register_import_source"(text, text, text, text[], text[], text) from public, anon, authenticated;
grant execute on function "app_private"."register_import_source"(text, text, text, text[], text[], text) to service_role;

create or replace function "app_private"."list_import_sources"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s."id", 'labelKey', s."label_key", 'descriptionKey', s."description_key",
    'fileTypes', s."file_types", 'entities', s."entities", 'docsLink', s."docs_link"
  ) order by s."id"), '[]'::jsonb)
  from "app_private".import_sources s
$$;
revoke execute on function "app_private"."list_import_sources"() from public, anon;
grant execute on function "app_private"."list_import_sources"() to authenticated, service_role;

-- Every run of the tenant, whoever started it: the CLI, an API or the UI.
-- Needs the permission that lists the tenant's runs.
create or replace function "app_private"."list_import_source_runs"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_source_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', r."id", 'source', r."source", 'status', r."status", 'createdAt', r."created_at"
    ) order by r."created_at" desc), '[]'::jsonb)
    from "app_private"."import_runs" r
    where r."tenant_id" = list_import_source_runs.tenant
      and (list_import_source_runs.source is null or r."source" = list_import_source_runs.source)
  );
end;
$$;
revoke execute on function "app_private"."list_import_source_runs"(uuid, text) from public, anon;
grant execute on function "app_private"."list_import_source_runs"(uuid, text) to authenticated, service_role;


-- Writes the items of one entity: an unknown key inserts, an equal hash is
-- unchanged and writes nothing, a changed hash updates unless the row changed
-- after the last import (conflicted). Returns the counts and the item errors.
create or replace function "app_private"."import_apply_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_apply_batch.run;
  v_entity text := import_apply_batch.entity;
  v_items jsonb := import_apply_batch.items;
  v_run "app_private"."import_runs";
  v_item jsonb;
  v_call jsonb;
  v_key text;
  v_scope text;
  v_data jsonb;
  v_hash text;
  v_source_at timestamptz;
  v_diff jsonb := '[]'::jsonb;
  v_rec "app_private"."import_records";
  v_other text;
  v_found boolean;
  v_done boolean;
  v_subject_id text;
  v_subject_type text;
  v_current timestamptz;
  v_owned text;
  v_natural text;
  v_ref_map jsonb := '{}'::jsonb;
  v_resolved jsonb := '{}'::jsonb;
  v_out jsonb;
  v_subjects jsonb;
  v_subject jsonb;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
  v_conflicted integer := 0;
  v_conflict_keys jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_issue text;
  v_message text;
  v_hint text;
  v_isolate boolean := false;
  v_clear_keys text[] := '{}';
  v_known jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_slot text;
begin
  select * into v_run from "app_private"."import_runs" r where r."id" = v_run_id;
  if v_entity <> all (array[]::text[]) then
    raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
  end if;
  if jsonb_typeof(v_items) <> 'array' then
    raise exception 'items must be an array of { key, scope, data, refs }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  v_ref_map := '{}'::jsonb;
  v_known := coalesce((
    select jsonb_object_agg(k."scope" || chr(31) || k."external_key", to_jsonb(k))
    from "app_private"."import_records" k
    where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
      and k."entity" = v_entity and k."role" = 'primary'
      and (k."scope", k."external_key") in (
        select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(v_items) e
      )
  ), '{}'::jsonb);

  -- Happy path runs the whole batch inside one subtransaction to avoid
  -- exceeding Postgres's 64-entry subtransaction cache; any failure rolls
  -- back and replays row-by-row with per-item isolation.
  loop
    v_diff := '[]'::jsonb;
    v_inserted := 0;
    v_updated := 0;
    v_unchanged := 0;
    v_conflicted := 0;
    v_conflict_keys := '[]'::jsonb;
    v_errors := '[]'::jsonb;
    v_warnings := '[]'::jsonb;
    v_clear_keys := '{}';
    v_seen := '{}'::jsonb;
    begin
      for v_item in
        select e.value from jsonb_array_elements(v_items) e
        order by e.value #>> '{data,orderBy}', e.value #>> '{data,readAt}', e.value ->> 'key'
      loop
        v_issue := null;
        v_key := v_item ->> 'key';
        v_scope := coalesce(v_item ->> 'scope', '');
        v_data := v_item -> 'data';

        if v_key is null or v_key = '' or jsonb_typeof(v_data) is distinct from 'object' then
          v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', 'IMPORT_ITEM_INVALID', 'message', 'an item needs a key and a data object'));
          perform "app_private"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', 'IMPORT_ITEM_INVALID', 'an item needs a key and a data object');
          continue;
        end if;

        

        if not v_isolate then
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "app_private"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"app_private"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "app_private"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "app_private"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "app_private"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "app_private"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "app_private"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "app_private"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "app_private"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "app_private"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "app_private"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "app_private"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
        else
          begin
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "app_private"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"app_private"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "app_private"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "app_private"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "app_private"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "app_private"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "app_private"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "app_private"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "app_private"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "app_private"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "app_private"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "app_private"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
          exception when others then
            get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
            v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
            perform "app_private"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), v_message);
          end;
        end if;
      end loop;

      

      if cardinality(v_clear_keys) > 0 then
        update "app_private".import_run_issues i
        set "resolved_at" = now()
        where i."tenant_id" = v_run."tenant_id"
          and i."source" = v_run."source"
          and i."entity" = v_entity
          and i."key" = any (v_clear_keys)
          and i."resolved_at" is null;
      end if;

      exit;
    exception when others then
      if v_isolate then
        raise;
      end if;
      v_isolate := true;
    end;
  end loop;

  perform "app_private"."import_note_warnings"(v_run_id, v_entity, v_warnings);

  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'unchanged', v_unchanged, 'conflicted', v_conflicted, 'errors', v_errors) || case when jsonb_array_length(v_conflict_keys) > 0 then jsonb_build_object('conflictKeys', v_conflict_keys) else '{}'::jsonb end || case when jsonb_array_length(v_diff) > 0 then jsonb_build_object('diff', v_diff) else '{}'::jsonb end || case when jsonb_array_length(v_warnings) > 0 then jsonb_build_object('warnings', v_warnings) else '{}'::jsonb end;
end;
$$;
revoke execute on function "app_private"."import_apply_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."import_apply_batch"(uuid, text, jsonb) to service_role;

-- Turns import mode on for the rest of the transaction (ADR 0141): the outbox
-- applies the imports.events policy, the audit log tags entries as
-- integration with the correlation id import:<run> (imports.audit decides rows
-- or one summary per entity) and ctx.importing() guards skip their side
-- effects. The setting is transaction-local and better_supabase.import_run()
-- only reports it to the service role, so no user session can turn it on.
create or replace function "app_private"."begin_import_session"(run uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can begin an import session' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  select r."status"::text into v_status from "app_private"."import_runs" r where r."id" = begin_import_session.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_status <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  perform set_config('better_supabase.import_run', begin_import_session.run::text, true);
  perform set_config('better_supabase.correlation_id', 'import:' || begin_import_session.run::text, true);
  perform set_config('better_supabase.import_events', '{}', true);
  perform set_config('better_supabase.import_audit', 'rows', true);
  return begin_import_session.run;
end;
$$;
revoke execute on function "app_private"."begin_import_session"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."begin_import_session"(uuid) to service_role;

-- The single write path of an import (service role). It begins the import
-- session for its writes and restores the caller's settings afterwards. A dry
-- run writes inside a subtransaction it rolls back, then keeps the counts.
create or replace function "app_private"."import_upsert_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_upsert_batch.run;
  v_entity text := import_upsert_batch.entity;
  v_run "app_private"."import_runs";
  v_result jsonb;
  v_row jsonb;
  v_name text;
  v_previous jsonb := '{}'::jsonb;
  v_before jsonb;
  v_keys jsonb := '[]'::jsonb;
  -- process_import_dry_run holds every batch of a dry run in one transaction
  -- and records the keys, issues and counts itself after its rollback.
  v_hold boolean := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '') = import_upsert_batch.run::text;
begin
  -- No row lock here: two batches of one run write at the same time, and the
  -- counts update at the end is the only statement that locks the run row.
  select * into v_run from "app_private"."import_runs" r where r."id" = v_run_id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  v_hold := v_hold and v_run."dry_run";
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? v_entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "app_private"."import_chunks" c on c."run_id" = v_run_id
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    raise exception 'an earlier import wave still has open chunks' using errcode = '55000', hint = 'IMPORT_DEPENDENCY_OPEN';
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    v_previous := v_previous || jsonb_build_object(v_name, coalesce(current_setting(v_name, true), ''));
  end loop;
  perform "app_private"."begin_import_session"(v_run_id);

  if v_hold then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "app_private"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    v_result := "app_private"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
    v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "app_private".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "app_private".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "app_private"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
    v_result := v_result || jsonb_build_object('keys', v_keys);
  elsif v_run."dry_run" then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "app_private"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    begin
      v_result := "app_private"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
      v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "app_private".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "app_private".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "app_private"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
      raise exception 'dry run' using errcode = 'BSDRY';
    exception when sqlstate 'BSDRY' then
      null;
    end;
    insert into "app_private"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);
  else
    v_result := "app_private"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
  end if;
  if not v_hold then

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "app_private"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "app_private"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "app_private"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    perform set_config(v_name, v_previous ->> v_name, true);
  end loop;

  if not v_hold then
    update "app_private"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
  end if;
  return v_result || jsonb_build_object('dryRun', v_run."dry_run");
end;
$$;
revoke execute on function "app_private"."import_upsert_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."import_upsert_batch"(uuid, text, jsonb) to service_role;

-- Bulk external key to subject. keys is an array of text, or of { key, scope,
-- role }; a scope that aliases another resolves through it.
create or replace function "app_private"."import_resolve"(run uuid, entity text, keys jsonb)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "app_private"."import_runs";
begin
  select * into v_run from "app_private"."import_runs" r where r."id" = import_resolve.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if jsonb_typeof(import_resolve.keys) <> 'array' then
    raise exception 'keys must be an array' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('key', q.key, 'scope', q.scope, 'role', q.role, 'subjectType', m."subject_type", 'subjectId', m."subject_id") order by q.ord)
    from (
      select k.ord,
        case when jsonb_typeof(k.value) = 'string' then k.value #>> '{}' else k.value ->> 'key' end as key,
        case when jsonb_typeof(k.value) = 'string' then '' else coalesce(k.value ->> 'scope', '') end as scope,
        case when jsonb_typeof(k.value) = 'string' then 'primary' else coalesce(k.value ->> 'role', 'primary') end as role
      from jsonb_array_elements(import_resolve.keys) with ordinality k(value, ord)
    ) q
    join lateral (
      select d."subject_type" as "subject_type", d."subject_id" as "subject_id", 0 as preference
      from "app_private"."import_dry_run_keys" d
      where v_run."dry_run" and d."run_id" = import_resolve.run and d."entity" = import_resolve.entity
        and d."external_key" = q.key and d."scope" = q.scope and q.role = 'primary'
        and d."action" <> 'error' and d."subject_id" is not null
      union all
      (select x."subject_type", x."subject_id", 1
      from "app_private"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source"
        and x."entity" = import_resolve.entity and x."external_key" = q.key and x."role" = q.role
        and (x."scope" = q.scope or x."scope" in (
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = q.scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? import_resolve.entity)
        ))
      order by (x."scope" = q.scope) desc
      limit 1)
      order by 3
      limit 1
    ) m on true
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."import_resolve"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."import_resolve"(uuid, text, jsonb) to service_role;

-- Closes a run that wrote through import_upsert_batch. A full run marks the
-- records of its entities it didn't see, and never deletes them.
create or replace function "app_private"."finish_import_run"(run uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := finish_import_run.run;
  v_run "app_private"."import_runs";
  v_entity text;
  v_missing integer;
  v_total integer := 0;
  v_counts jsonb;
  v_outcome text := 'completed';
  v_expected integer;
  v_applied integer;
begin
  select * into v_run from "app_private"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if exists (select 1 from "app_private"."import_chunks" c where c."run_id" = v_run_id and c."status" <> 'done') then
    raise exception 'the import has chunks that are not done' using errcode = 'PT409', hint = 'IMPORT_CHUNKS_OPEN';
  end if;
  v_counts := v_run."counts";

  if v_run."full" then
    for v_entity in select k.key from jsonb_object_keys(v_run."counts") k(key) loop
      select count(*)::integer into v_missing from "app_private"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
        and x."role" = 'primary' and x."last_run_id" <> v_run_id
        and x."scope" in (select y."scope" from "app_private"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      if not v_run."dry_run" then
        update "app_private"."import_records" x set "went_missing_at" = coalesce(x."went_missing_at", now())
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
          and x."last_run_id" <> v_run_id
          and x."scope" in (select y."scope" from "app_private"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      end if;
      v_counts := jsonb_set(v_counts, array[v_entity, 'missing'], to_jsonb(v_missing));
    end loop;
  end if;

  if v_run."plan" is not null and jsonb_typeof(v_run."plan") = 'object' then
    -- The plan's entity counts; waves and unordered are its other keys.
    for v_entity in select k.key from jsonb_each(v_run."plan") k where jsonb_typeof(k.value) = 'number' loop
      v_expected := coalesce((v_run."plan" ->> v_entity)::integer, 0);
      v_applied := coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'unchanged')::integer, 0);
      if v_applied < v_expected then
        v_outcome := 'incomplete';
        v_counts := jsonb_set(coalesce(v_counts, '{}'::jsonb), array[v_entity, 'missing'], to_jsonb(v_expected - v_applied), true);
      end if;
    end loop;
  end if;
  if v_outcome = 'completed' and (
    jsonb_array_length(coalesce(v_run."errors", '[]'::jsonb)) > 0
    or exists (
      select 1 from jsonb_each(coalesce(v_counts, '{}'::jsonb)) v_entity_counts(key, value)
      where coalesce((v_entity_counts.value ->> 'conflicted')::integer, 0) > 0
    )
  ) then
    v_outcome := 'completed_with_issues';
  end if;

  update "app_private"."import_runs" r set "status" = 'completed', "outcome" = v_outcome, "finished_at" = now(), "counts" = v_counts
  where r."id" = v_run_id;

  if not v_run."dry_run" then
    for v_entity in select k.key from jsonb_object_keys(v_counts) k(key) loop
      v_total := v_total + coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0) + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0);
      null;
    end loop;
    null;
  else
    delete from "app_private"."import_dry_run_keys" d where d."run_id" = v_run_id;
  end if;
  return v_counts;
end;
$$;
revoke execute on function "app_private"."finish_import_run"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."finish_import_run"(uuid) to service_role;

create or replace function "app_private"."heartbeat_import_run"(run uuid, seconds integer default 30)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_until timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can heartbeat an import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "app_private"."import_runs" r set "heartbeat_at" = now(), "lease_expires_at" = now() + make_interval(secs => greatest(heartbeat_import_run.seconds, 1))
  where r."id" = heartbeat_import_run.run and r."status" = 'running'
  returning r."lease_expires_at" into v_until;
  if v_until is null then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  return v_until;
end;
$$;
revoke execute on function "app_private"."heartbeat_import_run"(uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."heartbeat_import_run"(uuid, integer) to service_role;

create or replace function "app_private"."import_ensure_ref"(tenant uuid, kind text, key text, defaults jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_created boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can ensure an import ref' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if import_ensure_ref.kind is null or import_ensure_ref.key is null or import_ensure_ref.key = '' then
    raise exception 'a ref needs a kind and a key' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select r."id" into v_id from "app_private".import_refs r
  where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
  if v_id is null then
    insert into "app_private".import_refs ("tenant_id", "kind", "key", "payload")
    values (import_ensure_ref.tenant, import_ensure_ref.kind, import_ensure_ref.key, coalesce(import_ensure_ref.defaults, '{}'::jsonb))
    on conflict ("tenant_id", "kind", "key") do nothing
    returning "id" into v_id;
    v_created := v_id is not null;
    if v_id is null then
      select r."id" into v_id from "app_private".import_refs r
      where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
    end if;
  end if;
  return jsonb_build_object(
    'id', v_id,
    'created', v_created,
    'warnings', case when v_created then jsonb_build_array(jsonb_build_object('code', 'IMPORT_REF_CREATED', 'kind', import_ensure_ref.kind, 'key', import_ensure_ref.key)) else '[]'::jsonb end
  );
end;
$$;
revoke execute on function "app_private"."import_ensure_ref"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."import_ensure_ref"(uuid, text, text, jsonb) to service_role;

create or replace function "app_private"."import_entities"()
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select array[]::text[] $$;
revoke execute on function "app_private"."import_entities"() from public, anon, authenticated;
grant execute on function "app_private"."import_entities"() to service_role;


create or replace function "app_private"."rebase_import_records"(tenant uuid, source text, entities text[] default null, keys text[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can rebase import records' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "app_private"."import_records" x
  set "subject_imported_updated_at" = coalesce((null), x."subject_imported_updated_at"),
      "owned_hash" = coalesce((null), x."owned_hash")
  where x."tenant_id" = rebase_import_records.tenant
    and x."source" = rebase_import_records.source
    and (rebase_import_records.entities is null or x."entity" = any (rebase_import_records.entities))
    and (rebase_import_records.keys is null or x."external_key" = any (rebase_import_records.keys));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "app_private"."rebase_import_records"(uuid, text, text[], text[]) from public, anon, authenticated;
grant execute on function "app_private"."rebase_import_records"(uuid, text, text[], text[]) to service_role;


-- Queues one job per chunk of an entity's items, so a worker writes a large
-- import in batches; the dedupe key makes a retry harmless.
create or replace function "app_private"."enqueue_import_chunks"(run uuid, entity text, chunks integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "app_private"."import_runs";
  v_chunk integer;
  v_failed integer[];
begin
  select * into v_run from "app_private"."import_runs" r where r."id" = enqueue_import_chunks.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if enqueue_import_chunks.chunks is null or enqueue_import_chunks.chunks < 1 then
    raise exception 'chunks must be at least 1' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select coalesce(array_agg(x."chunk"), '{}') into v_failed from "app_private"."import_chunks" x
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed';
  -- A failed chunk that still has its items goes back to pending, with a new
  -- job, so a retry reaches it.
  update "app_private"."import_chunks" x set "status" = 'pending', "claimed_at" = null,
    "done_at" = null, "result" = null
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed' and x."items" is not null;
  for v_chunk in 0 .. enqueue_import_chunks.chunks - 1 loop
    if v_chunk = any (v_failed) then
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text || ':retry:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    else
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text, dedupe_running => false);
    end if;
  end loop;
  return enqueue_import_chunks.chunks;
end;
$$;
revoke execute on function "app_private"."enqueue_import_chunks"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "app_private"."enqueue_import_chunks"(uuid, text, integer) to service_role;

-- Stores the items of one chunk of an entity, ready for a worker. Storing a chunk
-- again before it is done replaces its items; a done chunk is left as it is and
-- the answer is false.
create or replace function "app_private"."store_import_chunk"(run uuid, entity text, chunk integer, items jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "app_private"."import_runs";
begin
  select * into v_run from "app_private"."import_runs" r where r."id" = store_import_chunk.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."staging_closed_at" is not null then
    raise exception 'the import''s staging is closed; no more chunks are taken' using errcode = 'PT409', hint = 'IMPORT_STAGING_CLOSED';
  end if;
  if store_import_chunk.chunk is null or store_import_chunk.chunk < 0 or jsonb_typeof(store_import_chunk.items) is distinct from 'array' then
    raise exception 'a chunk has a number from 0 and an array of items' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  insert into "app_private"."import_chunks" ("run_id", "tenant_id", "entity", "chunk", "items")
  values (store_import_chunk.run, v_run."tenant_id", store_import_chunk.entity, store_import_chunk.chunk, store_import_chunk.items)
  on conflict ("run_id", "entity", "chunk") do update
    set "items" = excluded."items", "status" = 'pending', "claimed_at" = null, "result" = null, "done_at" = null
    where "app_private"."import_chunks"."status" <> 'done';
  return found;
end;
$$;
revoke execute on function "app_private"."store_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."store_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- Marks a chunk failed with the message a worker gives, so a run can report it
-- instead of retrying it forever. Storing the chunk again makes it pending. A done
-- chunk stays done and the answer is false. A final failure (the queue's last
-- attempt) also fails the run with the chunk's message.

create or replace function "app_private"."fail_import_chunk"(run uuid, entity text, chunk integer, message text, final boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_message text := left(coalesce(fail_import_chunk.message, ''), 500);
begin
  update "app_private"."import_chunks" x set "status" = 'failed', "done_at" = now(),
    "result" = jsonb_build_object('failed', true, 'message', v_message)
  where x."run_id" = fail_import_chunk.run and x."entity" = fail_import_chunk.entity
    and x."chunk" = fail_import_chunk.chunk and x."status" in ('pending', 'claimed', 'failed');
  if not found then
    return false;
  end if;
  if coalesce(fail_import_chunk.final, false) then
    update "app_private"."import_runs" r set "status" = 'failed', "outcome" = 'failed', "finished_at" = now(),
      "errors" = r."errors" || jsonb_build_array(jsonb_build_object(
        'entity', fail_import_chunk.entity, 'key', null, 'code', 'IMPORT_CHUNK_FAILED',
        'message', 'chunk ' || fail_import_chunk.chunk::text || ': ' || v_message))
    where r."id" = fail_import_chunk.run and r."status" in ('pending', 'running');
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."fail_import_chunk"(uuid, text, integer, text, boolean) from public, anon, authenticated;
grant execute on function "app_private"."fail_import_chunk"(uuid, text, integer, text, boolean) to service_role;

-- Takes a pending chunk, or one whose claim is older than lease seconds (a worker
-- that died), and returns { entity, chunk, items }. Null when the chunk is done,
-- missing or held by a live worker. Rows another worker holds are skipped, not waited for.
create or replace function "app_private"."claim_import_chunk"(run uuid, entity text, chunk integer, lease integer default 300)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_items jsonb;
begin
  with pick as (
    select x."run_id", x."entity", x."chunk"
    from "app_private"."import_chunks" x
    where x."run_id" = claim_import_chunk.run and x."entity" = claim_import_chunk.entity and x."chunk" = claim_import_chunk.chunk
      and x."items" is not null
      and (x."status" = 'pending' or (x."status" = 'claimed' and x."claimed_at" < now() - make_interval(secs => greatest(claim_import_chunk.lease, 1))))
    for update skip locked
  )
  update "app_private"."import_chunks" x set "status" = 'claimed', "claimed_at" = now()
  from pick
  where x."run_id" = pick."run_id" and x."entity" = pick."entity" and x."chunk" = pick."chunk"
  returning x."items" into v_items;
  if v_items is null then
    return null;
  end if;
  return jsonb_build_object('entity', claim_import_chunk.entity, 'chunk', claim_import_chunk.chunk, 'items', v_items);
end;
$$;
revoke execute on function "app_private"."claim_import_chunk"(uuid, text, integer, integer) from public, anon, authenticated;
grant execute on function "app_private"."claim_import_chunk"(uuid, text, integer, integer) to service_role;

-- Marks a claimed chunk done and keeps what its batch answered. Its items are
-- written, so they are dropped.
create or replace function "app_private"."complete_import_chunk"(run uuid, entity text, chunk integer, result jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "app_private"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = complete_import_chunk.result, "items" = null
  where x."run_id" = complete_import_chunk.run and x."entity" = complete_import_chunk.entity
    and x."chunk" = complete_import_chunk.chunk and x."status" = 'claimed';
  return found;
end;
$$;
revoke execute on function "app_private"."complete_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."complete_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- One worker step: claim the chunk, write it with import_upsert_batch and mark it
-- done, in one transaction, so a failure leaves the chunk pending for the next try.
-- A chunk that is done answers what its batch answered; one that is missing or
-- held by another worker, or of a run that is not running, answers { skipped: true };
-- one marked failed answers { failed: true, message }. A chunk whose earlier wave
-- is still open is queued again with a delay and answers { waiting: true }.
create or replace function "app_private"."process_import_chunk"(run uuid, entity text, chunk integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "app_private"."import_runs";
  v_done jsonb;
  v_claim jsonb;
  v_result jsonb;
begin
  select x."result" into v_done from "app_private"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'done';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('done', true);
  end if;
  select x."result" into v_done from "app_private"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'failed';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('failed', true);
  end if;
  select * into v_run from "app_private"."import_runs" r where r."id" = process_import_chunk.run;
  if not found or v_run."status" <> 'running' then
    return jsonb_build_object('skipped', true);
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? process_import_chunk.entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "app_private"."import_chunks" c on c."run_id" = process_import_chunk.run
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', process_import_chunk.run, 'entity', process_import_chunk.entity, 'chunk', process_import_chunk.chunk), delay => 10, dedupe_key => process_import_chunk.run::text || ':' || process_import_chunk.entity || ':' || process_import_chunk.chunk::text || ':wait:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    return jsonb_build_object('waiting', true);
  end if;
  v_claim := "app_private"."claim_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk);
  if v_claim is null then
    return jsonb_build_object('skipped', true);
  end if;
  v_result := "app_private"."import_upsert_batch"(process_import_chunk.run, process_import_chunk.entity, v_claim -> 'items');
  perform "app_private"."complete_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk, v_result);
  return v_result;
end;
$$;
revoke execute on function "app_private"."process_import_chunk"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "app_private"."process_import_chunk"(uuid, text, integer) to service_role;

-- How many chunks of a run are pending, claimed and done, so a caller knows when to
-- finish the run.
create or replace function "app_private"."import_chunk_progress"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'pending', count(*) filter (where x."status" = 'pending'),
    'claimed', count(*) filter (where x."status" = 'claimed'),
    'done', count(*) filter (where x."status" = 'done'),
    'failed', count(*) filter (where x."status" = 'failed'),
    'stagingClosed', exists (
      select 1 from "app_private"."import_runs" r
      where r."id" = import_chunk_progress.run and r."staging_closed_at" is not null)
  )
  from "app_private"."import_chunks" x
  where x."run_id" = import_chunk_progress.run
$$;
revoke execute on function "app_private"."import_chunk_progress"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."import_chunk_progress"(uuid) to service_role;

-- Marks that every chunk of a run is stored: store_import_chunk refuses new
-- ones with IMPORT_STAGING_CLOSED, and with chunks.requireClosedStaging
-- finish_import_run waits for it. Closing again keeps the first time; a run
-- that is not pending or running answers IMPORT_RUN_NOT_RUNNING.
create or replace function "app_private"."close_import_staging"(run uuid)
returns timestamptz
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "app_private"."import_runs";
begin
  select * into v_run from "app_private"."import_runs" r where r."id" = close_import_staging.run for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "app_private"."import_runs" r set "staging_closed_at" = coalesce(r."staging_closed_at", now())
  where r."id" = close_import_staging.run
  returning r."staging_closed_at" into v_run."staging_closed_at";
  return v_run."staging_closed_at";
end;
$$;
revoke execute on function "app_private"."close_import_staging"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."close_import_staging"(uuid) to service_role;

-- Writes every pending chunk of a dry run in one transaction and rolls it back
-- at the end, so a later entity resolves the rows an earlier one would create
-- (ADR 1294). Store all chunks first; the call is as long as the whole import.
-- It locks the run and its chunks for the whole call, so a second call waits
-- and a queue worker's process_import_chunk skips them; don't also enqueue the
-- chunks of a dry run.
create or replace function "app_private"."process_import_dry_run"(run uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := process_import_dry_run.run;
  v_run "app_private"."import_runs";
  v_entity text;
  v_chunk record;
  v_result jsonb;
  v_keys jsonb;
  v_row jsonb;
  v_entry jsonb;
  v_found jsonb := '[]'::jsonb;
  v_message text;
  v_hint text;
  v_processed integer := 0;
  v_failed integer := 0;
  v_previous text := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '');
begin
  select * into v_run from "app_private"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not v_run."dry_run" then
    raise exception 'only a dry run writes its chunks in one rolled-back transaction' using errcode = '22023', hint = 'IMPORT_NOT_DRY_RUN';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;

  -- A chunk a worker claimed within the default lease is still being written
  -- in another transaction, so its rows would be missing here.
  if exists (
    select 1 from "app_private"."import_chunks" x
    where x."run_id" = v_run_id and x."status" = 'claimed'
      and x."claimed_at" >= now() - interval '300 seconds'
  ) then
    raise exception 'a worker holds a chunk of this dry run; process a dry run with process_import_dry_run only' using errcode = 'PT409', hint = 'IMPORT_DRY_RUN_BUSY';
  end if;
  -- Locked outside the rolled-back block, so the locks outlive its rollback.
  perform 1 from "app_private"."import_chunks" x
  where x."run_id" = v_run_id and x."status" in ('pending', 'claimed') and x."items" is not null
  for update;

  perform set_config('better_supabase.import_dry_run_hold', v_run_id::text, true);
  begin
    for v_chunk in
      select x."entity" as entity, x."chunk" as chunk
      from "app_private"."import_chunks" x
      left join lateral (
        select w.n from jsonb_array_elements(case when jsonb_typeof(v_run."plan" -> 'waves') = 'array' then v_run."plan" -> 'waves' else '[]'::jsonb end) with ordinality as w(wave, n)
        where w.wave ? x."entity"
        limit 1
      ) wave on true
      left join lateral (
        select min(o."created_at") as first_at from "app_private"."import_chunks" o
        where o."run_id" = v_run_id and o."entity" = x."entity"
      ) staged on true
      where x."run_id" = v_run_id and x."status" = 'pending' and x."items" is not null
      order by wave.n nulls last, staged.first_at, x."entity", x."chunk"
    loop
      begin
        v_result := "app_private"."process_import_chunk"(v_run_id, v_chunk.entity, v_chunk.chunk);
        v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'result', v_result));
      exception when others then
        get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
        -- A chunk whose earlier wave failed stays pending.
        if v_hint is distinct from 'IMPORT_DEPENDENCY_OPEN' then
          v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'failed', true, 'message', v_message));
        end if;
      end;
    end loop;
    raise exception 'dry run' using errcode = 'BSDRY';
  exception when sqlstate 'BSDRY' then
    null;
  end;
  perform set_config('better_supabase.import_dry_run_hold', v_previous, true);

  for v_entry in select e.value from jsonb_array_elements(v_found) e loop
    v_entity := v_entry ->> 'entity';
    if coalesce((v_entry ->> 'failed')::boolean, false) then
      perform "app_private"."fail_import_chunk"(v_run_id, v_entity, (v_entry ->> 'chunk')::integer, v_entry ->> 'message');
      v_failed := v_failed + 1;
      continue;
    end if;
    v_result := v_entry -> 'result';
    if coalesce((v_result ->> 'skipped')::boolean, false) then
      continue;
    end if;
    v_keys := coalesce(v_result -> 'keys', '[]'::jsonb);
    v_result := v_result - 'keys';
    update "app_private"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = v_result, "items" = null, "claimed_at" = null
    where x."run_id" = v_run_id and x."entity" = v_entity and x."chunk" = (v_entry ->> 'chunk')::integer
      and x."status" in ('pending', 'claimed');
    if not found then
      continue;
    end if;
    
    insert into "app_private"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "app_private"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "app_private"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "app_private"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
    update "app_private"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
    v_processed := v_processed + 1;
  end loop;

  return jsonb_build_object('processed', v_processed, 'failed', v_failed,
    'counts', (select r."counts" from "app_private"."import_runs" r where r."id" = v_run_id));
end;
$$;
revoke execute on function "app_private"."process_import_dry_run"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."process_import_dry_run"(uuid) to service_role;

-- The imports job of maintenance(): drops the items of chunks whose run ended
-- and of failed chunks older than keepFailedItems.
create or replace function "app_private"."import_chunk_maintenance"()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_canceled integer := 0;
  v_failed integer := 0;
  v_cleared integer;
  v_stale "app_private"."import_runs";
begin
  update "app_private"."import_chunks" x set "items" = null
  where x."items" is not null
    and (x."run_id" in (
        select r."id" from "app_private"."import_runs" r
        where r."status" in ('completed', 'canceled')
          or (r."status" = 'failed' and r."finished_at" < now() - interval '7 days'))
      or (x."status" = 'failed' and x."done_at" < now() - interval '7 days'));
  get diagnostics v_cleared = row_count;
  return jsonb_build_object('cleared', v_cleared, 'canceled', v_canceled, 'failed', v_failed);
end;
$$;
revoke execute on function "app_private"."import_chunk_maintenance"() from public, anon, authenticated;
grant execute on function "app_private"."import_chunk_maintenance"() to service_role;

-- Clears the content hash of the records of a source (and entity) that a run of
-- another mapper version last wrote, so the next import treats them as changed and
-- rewrites them through their target (a row a user changed since stays as it is, as
-- for any changed hash). Returns how many records it cleared.
create or replace function "app_private"."reapply_import_records"(tenant uuid, source text, mapper_version text, entity text default null)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  update "app_private"."import_records" x set "content_hash" = ''
  where x."tenant_id" = reapply_import_records.tenant and x."source" = reapply_import_records.source
    and (reapply_import_records.entity is null or x."entity" = reapply_import_records.entity)
    and x."content_hash" <> ''
    and (select r."mapper_version" from "app_private"."import_runs" r where r."id" = x."last_run_id") is distinct from reapply_import_records.mapper_version;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "app_private"."reapply_import_records"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "app_private"."reapply_import_records"(uuid, text, text, text) to service_role;

-- The record map of a source as { entity, scope, key, role, hash, subjectType,
-- subjectId }, one object per record in key order, so a caller can compare what the
-- source sends with what was imported without reading the rows.
create or replace function "app_private"."export_import_hashes"(tenant uuid, source text, entity text default null)
returns setof jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('entity', x."entity", 'scope', x."scope", 'key', x."external_key", 'role', x."role",
    'hash', x."content_hash", 'subjectType', x."subject_type", 'subjectId', x."subject_id")
  from "app_private"."import_records" x
  where x."tenant_id" = export_import_hashes.tenant and x."source" = export_import_hashes.source
    and (export_import_hashes.entity is null or x."entity" = export_import_hashes.entity)
  order by x."entity", x."scope", x."external_key", x."role"
$$;
revoke execute on function "app_private"."export_import_hashes"(uuid, text, text) from public, anon, authenticated;
grant execute on function "app_private"."export_import_hashes"(uuid, text, text) to service_role;

-- Keyset-paginated record map of a source as typed columns, avoiding jsonb
-- construction and unbounded scans on large imports.
create or replace function "app_private"."export_import_hashes_page"(
  p_tenant_id uuid,
  p_source text,
  p_entity text default null,
  p_role text default null,
  p_after_entity text default null,
  p_after_scope text default null,
  p_after_key text default null,
  p_limit integer default 1000
)
returns table (
  entity text,
  scope text,
  external_key text,
  role text,
  content_hash text,
  subject_type text,
  subject_id text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    x."entity" as entity,
    x."scope" as scope,
    x."external_key" as external_key,
    x."role" as role,
    x."content_hash" as content_hash,
    x."subject_type" as subject_type,
    x."subject_id" as subject_id
  from "app_private"."import_records" x
  where x."tenant_id" = export_import_hashes_page.p_tenant_id
    and x."source" = export_import_hashes_page.p_source
    and (export_import_hashes_page.p_entity is null or x."entity" = export_import_hashes_page.p_entity)
    and (export_import_hashes_page.p_role is null or x."role" = export_import_hashes_page.p_role)
    and (
      export_import_hashes_page.p_after_entity is null
      or (x."entity", x."scope", x."external_key") > (
        export_import_hashes_page.p_after_entity,
        coalesce(export_import_hashes_page.p_after_scope, ''),
        coalesce(export_import_hashes_page.p_after_key, '')
      )
    )
  order by x."entity", x."scope", x."external_key", x."role"
  limit least(greatest(coalesce(export_import_hashes_page.p_limit, 1000), 1), 10000)
$$;
revoke execute on function "app_private"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) from public, anon, authenticated;
grant execute on function "app_private"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."import_runs" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "app_private"."import_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."import_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."import_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."import_records" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "app_private"."import_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."import_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."import_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block-data imports
-- @bsb-hash sha256:b3b70731ac2580c40b791bbb3edbc34cb118577647dc2108cf4866a587c981b2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('imports', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block imports@4 managed
-- @bsb-hash sha256:e81706b6c30b5e570b8cc362a70c68b3f8c4bff8af04017879db3b773ec5294e
-- Import runs and the external record map. import_upsert_batch writes items through the targets blocks and the app register, skips equal content, reports rows a user changed since the last import and marks missing keys on full runs. The dry run, parsing and mapping live in TypeScript.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."import_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source" text not null,
  "status" text not null default 'pending',
  "mapping" jsonb not null default '{}'::jsonb,
  "counts" jsonb not null default '{}'::jsonb,
  "errors" jsonb not null default '[]'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."import_runs" add column "dry_run" boolean not null default false;
alter table "better_supabase"."import_runs" add column "diff" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column "full" boolean not null default false;
alter table "better_supabase"."import_runs" add column "input_checksum" text;
alter table "better_supabase"."import_runs" add column "correlation_id" text;
alter table "better_supabase"."import_runs" add column "mapper_version" text;
alter table "better_supabase"."import_runs" add column "scope_aliases" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column "started_at" timestamptz;
alter table "better_supabase"."import_runs" add column "finished_at" timestamptz;
alter table "better_supabase"."import_runs" add column "plan" jsonb;
alter table "better_supabase"."import_runs" add column "outcome" text;
alter table "better_supabase"."import_runs" add column "lease_expires_at" timestamptz;
alter table "better_supabase"."import_runs" add column "heartbeat_at" timestamptz;
alter table "better_supabase"."import_runs" add column "staging_closed_at" timestamptz;
alter table "better_supabase"."import_runs" add constraint "bsb_import_runs_status"
  check ("status" in ('pending', 'running', 'completed', 'failed', 'canceled'));
alter table "better_supabase"."import_runs" enable row level security;
revoke all on "better_supabase"."import_runs" from public, anon, authenticated;
grant select on "better_supabase"."import_runs" to authenticated;
grant all on "better_supabase"."import_runs" to service_role;
create index "import_runs_tenant_idx" on "better_supabase"."import_runs" ("tenant_id");
-- One pending or running run per organization and source.
create unique index "import_runs_active_idx" on "better_supabase"."import_runs" ("tenant_id", "source") where "status" in ('pending', 'running');

create table "better_supabase"."import_records" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "source" text not null,
  "scope" text not null default '',
  "entity" text not null,
  "external_key" text not null,
  "role" text not null default 'primary',
  "subject_type" text not null,
  "subject_id" text not null,
  "content_hash" text not null,
  "first_run_id" uuid not null,
  "last_run_id" uuid not null,
  "subject_imported_updated_at" timestamptz,
  "source_updated_at" timestamptz,
  "owned_hash" text,
  "went_missing_at" timestamptz,
  constraint "import_records_key" unique ("tenant_id", "source", "scope", "entity", "external_key", "role")
);
create index "import_records_subject_idx" on "better_supabase"."import_records" ("tenant_id", "subject_type", "subject_id");
create index "import_records_export_hashes_idx" on "better_supabase"."import_records" ("tenant_id", "source", "role", "entity", "scope", "external_key");
alter table "better_supabase"."import_records" enable row level security;
revoke all on "better_supabase"."import_records" from public, anon, authenticated;
grant select on "better_supabase"."import_records" to authenticated;
grant all on "better_supabase"."import_records" to service_role;
create table "better_supabase".import_refs (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null,
  "key" text not null,
  "payload" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  constraint import_refs_key unique ("tenant_id", "kind", "key")
);
alter table "better_supabase".import_refs enable row level security;
revoke all on "better_supabase".import_refs from public, anon, authenticated;
grant all on "better_supabase".import_refs to service_role;

create table "better_supabase"."import_chunks" (
  "run_id" uuid not null references "better_supabase"."import_runs" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "entity" text not null,
  "chunk" integer not null,
  "items" jsonb,
  "status" text not null default 'pending',
  "result" jsonb,
  "claimed_at" timestamptz,
  "done_at" timestamptz,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "chunk")
);
-- A done chunk keeps its result and drops its items (ADR 1223).
alter table "better_supabase"."import_chunks" alter column "items" drop not null;
alter table "better_supabase"."import_chunks" add constraint "bsb_import_chunks_status"
  check ("status" in ('pending', 'claimed', 'done', 'failed'));
alter table "better_supabase"."import_chunks" enable row level security;
revoke all on "better_supabase"."import_chunks" from public, anon, authenticated;
grant all on "better_supabase"."import_chunks" to service_role;
create index "import_chunks_tenant_idx" on "better_supabase"."import_chunks" ("tenant_id");
create index "import_chunks_open_idx" on "better_supabase"."import_chunks" ("run_id", "entity") where "status" <> 'done';


create table "better_supabase".import_run_issues (
  "id" uuid primary key default gen_random_uuid(),
  "run_id" uuid not null,
  "tenant_id" uuid not null,
  "source" text not null,
  "entity" text not null,
  "key" text not null,
  "kind" text not null,
  "code" text not null,
  "message" text not null,
  "created_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  constraint bsb_import_run_issues_kind check ("kind" in ('conflict', 'error', 'warning'))
);
create index import_run_issues_tenant_idx
  on "better_supabase".import_run_issues ("tenant_id");
create index import_run_issues_open_idx
  on "better_supabase".import_run_issues ("tenant_id", "source", "entity", "key")
  where "resolved_at" is null;
create index import_run_issues_run_idx
  on "better_supabase".import_run_issues ("run_id", "entity", "created_at", "id");
create index import_run_issues_page_idx
  on "better_supabase".import_run_issues ("run_id", "created_at", "id");
alter table "better_supabase".import_run_issues enable row level security;
revoke all on "better_supabase".import_run_issues from public, anon, authenticated;
grant all on "better_supabase".import_run_issues to service_role;

create table "better_supabase"."import_dry_run_keys" (
  "run_id" uuid not null,
  "tenant_id" uuid not null,
  "entity" text not null,
  "scope" text not null default '',
  "external_key" text not null,
  "action" text not null,
  "subject_type" text,
  "subject_id" text,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "scope", "external_key"),
  constraint bsb_import_dry_run_keys_action check ("action" in ('create', 'update', 'unchanged', 'conflict', 'error'))
);
create index import_dry_run_keys_tenant_idx on "better_supabase"."import_dry_run_keys" ("tenant_id");
alter table "better_supabase"."import_dry_run_keys" enable row level security;
revoke all on "better_supabase"."import_dry_run_keys" from public, anon, authenticated;
grant all on "better_supabase"."import_dry_run_keys" to service_role;

create or replace function "better_supabase"."start_import_run"(tenant uuid, source text, options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_options jsonb := coalesce(start_import_run.options, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', start_import_run.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if start_import_run.source is null or start_import_run.source = '' then
    raise exception 'an import run needs a source' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if jsonb_typeof(coalesce(v_options -> 'scopeAliases', '[]'::jsonb)) <> 'array' then
    raise exception 'scopeAliases must be an array of { scope, of, entities }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    insert into "better_supabase"."import_runs" as r ("tenant_id", "source", "mapping", "dry_run", "full", "input_checksum", "correlation_id", "mapper_version", "scope_aliases", "plan", "lease_expires_at", "created_by")
    values (
      start_import_run.tenant,
      start_import_run.source,
      coalesce(v_options -> 'mapping', '{}'::jsonb),
      coalesce((v_options ->> 'dryRun')::boolean, false),
      coalesce((v_options ->> 'full')::boolean, false),
      v_options ->> 'inputChecksum',
      v_options ->> 'correlationId',
      nullif(v_options ->> 'mapperVersion', ''),
      coalesce(v_options -> 'scopeAliases', '[]'::jsonb),
      v_options -> 'plan',
      now() + interval '30 seconds',
      auth.uid()
    )
    returning r."id" into v_id;
  exception when unique_violation then
    raise exception 'an import of this source is already pending or running' using errcode = '55P03', hint = 'IMPORT_RUN_ACTIVE';
  end;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) to authenticated, service_role;

-- The first release's entry point: a run without options.
create or replace function "better_supabase"."start_import"(tenant uuid, source text, mapping jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select "better_supabase"."start_import_run"(start_import.tenant, start_import.source, jsonb_build_object('mapping', coalesce(start_import.mapping, '{}'::jsonb)));
$$;
revoke execute on function "better_supabase"."start_import"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import"(uuid, text, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."get_import_run"(id uuid, include_details boolean default true)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = get_import_run.id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to read this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if coalesce(get_import_run.include_details, true) then
    return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', v_run."errors", 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
  end if;
  return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', '[]'::jsonb, 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', 0
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_import_run"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."get_import_run"(uuid, boolean) to authenticated, service_role;

-- Newest first. filters is { source, status (each a value or a list), sort,
-- direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749).
create or replace function "better_supabase"."list_import_runs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_import_runs.filters, '{}'::jsonb);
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
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('source', 'status') then
      raise exception 'facet is one of source, status' using errcode = '22023', hint = 'IMPORT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'source' then (r."source")::text when 'status' then (r."status")::text end) as v
      from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
      select 1 from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
revoke execute on function "better_supabase"."list_import_runs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_import_runs"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."cancel_import_run"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = cancel_import_run.id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to cancel this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'this import already finished' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "status" = 'canceled', "finished_at" = now()
  where r."id" = cancel_import_run.id;

  if v_run."dry_run" then
    delete from "better_supabase"."import_chunks" x where x."run_id" = cancel_import_run.id;
    delete from "better_supabase".import_run_issues i where i."run_id" = cancel_import_run.id;
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = cancel_import_run.id;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."cancel_import_run"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_import_run"(uuid) to authenticated, service_role;

-- The run moves from pending to running before the first batch, so a run
-- that dies mid-way is visible as running rather than pending.
create or replace function "better_supabase"."mark_import_running"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_runs" set "status" = 'running', "started_at" = now()
  where "id" = mark_import_running.id and "status" = 'pending';
  if not found then
    raise exception 'no pending import with this id' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."mark_import_running"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_import_running"(uuid) to service_role;

-- Closes a run whose rows the caller wrote itself (`defineImport` without a
-- target); `finish_import_run` closes a run that used `import_upsert_batch`.
create or replace function "better_supabase"."finish_import"(id uuid, status text, count integer, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_source text;
begin
  update "better_supabase"."import_runs" set "status" = finish_import.status,
    "finished_at" = now(),
    "counts" = case when finish_import.status = 'completed' then jsonb_build_object("source", jsonb_build_object('inserted', finish_import.count, 'updated', 0, 'unchanged', 0, 'conflicted', 0, 'missing', 0)) else "counts" end,
    "errors" = case when finish_import.error is null then "errors" else "errors" || jsonb_build_array(jsonb_build_object('entity', "source", 'key', null, 'code', 'IMPORT_ITEM_INVALID', 'message', finish_import.error)) end
  where "id" = finish_import.id
  returning "tenant_id", "source" into v_tenant, v_source;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if finish_import.status = 'failed' then
    null;
  else
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."finish_import"(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import"(uuid, text, integer, text) to service_role;

create or replace function "better_supabase"."import_note_issue"(run uuid, entity text, key text, kind text, code text, message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_note_issue.run;
  if v_tenant is null or import_note_issue.key is null or import_note_issue.key = '' then
    return;
  end if;
  insert into "better_supabase".import_run_issues ("run_id", "tenant_id", "source", "entity", "key", "kind", "code", "message")
  values (import_note_issue.run, v_tenant, v_source, import_note_issue.entity, import_note_issue.key, import_note_issue.kind, import_note_issue.code, import_note_issue.message);
end;
$$;

create or replace function "better_supabase"."import_note_warnings"(run uuid, entity text, warnings jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_warning jsonb;
begin
  if jsonb_typeof(import_note_warnings.warnings) is distinct from 'array' then
    return;
  end if;
  for v_warning in select value from jsonb_array_elements(import_note_warnings.warnings) loop
    perform "better_supabase"."import_note_issue"(
      import_note_warnings.run,
      import_note_warnings.entity,
      coalesce(v_warning ->> 'key', ''),
      'warning',
      coalesce(v_warning ->> 'code', 'IMPORT_WARNING'),
      coalesce(v_warning ->> 'message', '')
    );
  end loop;
end;
$$;
revoke execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) from public, anon, authenticated;
-- process_import_dry_run (security invoker, service role) re-records a dry
-- run's issues after its rollback.
grant execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) to service_role;
grant execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) to service_role;

create or replace function "better_supabase"."import_clear_issues"(run uuid, entity text, key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_clear_issues.run;
  if v_tenant is null then
    return;
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = v_tenant and i."source" = v_source
    and i."entity" = import_clear_issues.entity and i."key" = import_clear_issues.key
    and i."resolved_at" is null;
end;
$$;
revoke execute on function "better_supabase"."import_clear_issues"(uuid, text, text) from public, anon, authenticated;

-- Pages the issues of one run by keyset on (created_at, id): pass the previous page's next_cursor as
-- after; there is no offset (ADR 1357). The total counts at most 10,000 rows and is null on a
-- keyset page, so a caller keeps the one it read on the first page.

create or replace function "better_supabase"."list_import_issues"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_issues.row_limit, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_total integer;
  v_rows jsonb;
  v_next text;
  v_found integer;
begin
  select r."tenant_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_issues.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import issues' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_issues.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  else
    select count(*) into v_total from (
      select 1 from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
      limit 10001
    ) c;
  end if;
  select coalesce(jsonb_agg(to_jsonb(t) - 'id' - 'n' order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."kind", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object(
    'rows', v_rows,
    'total', case when v_total is null then null else least(v_total, 10000) end,
    'capped', coalesce(v_total > 10000, false),
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) to authenticated, service_role;

-- Every conflict of one run, paged by keyset on (created_at, id), where a batch's
-- conflictKeys stops at 100. Pass the previous page's next_cursor as after.
create or replace function "better_supabase"."list_import_conflicts"(run uuid, entity text default null, after text default null, row_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_conflicts.row_limit, 100), 1), 1000);
  v_after_at timestamptz;
  v_after_id uuid;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_conflicts.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import conflicts' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_conflicts.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('entity', t."entity", 'key', t."key", 'code', t."code", 'message', t."message", 'createdAt', t."created_at", 'resolvedAt', t."resolved_at") order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_conflicts.run and i."kind" = 'conflict'
        and (list_import_conflicts.entity is null or i."entity" = list_import_conflicts.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object('rows', v_rows, 'next_cursor', case when v_found > v_limit then v_next else null end);
end;
$$;
revoke execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) to authenticated, service_role;

-- Counts and the changed fields of a dry run, paged by position in the diff: pass the previous
-- page's next_cursor as after; there is no offset (ADR 1357).

create or replace function "better_supabase"."list_import_diff"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_counts jsonb;
  v_diff jsonb;
  v_limit integer := least(greatest(coalesce(list_import_diff.row_limit, 50), 1), 200);
  v_after integer := 0;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id", r."counts", r."diff" into v_tenant, v_counts, v_diff from "better_supabase"."import_runs" r where r."id" = list_import_diff.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list the import diff' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_diff.after is not null then
    if list_import_diff.after !~ '^[0-9]{1,9}$' then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_after := list_import_diff.after::integer;
  end if;
  select coalesce(jsonb_agg(d.value order by d.ord) filter (where d.n <= v_limit), '[]'::jsonb),
    count(*),
    max(d.ord::text) filter (where d.n = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.value, p.ord, row_number() over (order by p.ord) as n
    from (
      select e.value, e.ord
      from jsonb_array_elements(coalesce(v_diff, '[]'::jsonb)) with ordinality e(value, ord)
      where e.ord > v_after
        and (list_import_diff.entity is null or e.value ->> 'entity' = list_import_diff.entity)
      order by e.ord
      limit v_limit + 1
    ) p
  ) d;
  return jsonb_build_object(
    'counts', case when list_import_diff.entity is null then v_counts else coalesce(v_counts -> list_import_diff.entity, '{}'::jsonb) end,
    'rows', v_rows,
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) to authenticated, service_role;

create or replace function "better_supabase"."resolve_import_conflict"(tenant uuid, source text, entity text, key text, action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_import_conflict.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to resolve an import conflict' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if resolve_import_conflict.action = 'keep' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = now()
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  elsif resolve_import_conflict.action = 'overwrite' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = null, "owned_hash" = null
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  else
    raise exception 'action must be keep or overwrite' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = resolve_import_conflict.tenant
    and i."source" = resolve_import_conflict.source
    and i."entity" = resolve_import_conflict.entity
    and i."key" = resolve_import_conflict.key
    and i."kind" = 'conflict'
    and i."resolved_at" is null;
  get diagnostics v_resolved = row_count;
  return jsonb_build_object('action', resolve_import_conflict.action, 'resolved', v_resolved);
end;
$$;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to service_role;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."import_integrity"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_checks jsonb := '[]'::jsonb;
  v_name text;
  v_severity text;
  v_count integer;
  v_ids jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', import_integrity.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to check this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  for v_name, v_severity, v_count, v_ids in
    select 'duplicate_keys', 'error', count(*)::integer, coalesce(jsonb_agg(sample), '[]'::jsonb) from (
      select min(d."id"::text) as sample from "better_supabase"."import_records" d
      where d."tenant_id" = import_integrity.tenant
        and (import_integrity.source is null or d."source" = import_integrity.source)
      group by d."entity", d."external_key"
      having count(distinct d."subject_id") > 1
    ) q
  loop
    v_checks := v_checks || jsonb_build_array(jsonb_build_object(
      'name', v_name, 'severity', v_severity, 'count', v_count, 'ids', coalesce(v_ids, '[]'::jsonb)));
  end loop;
  return jsonb_build_object('checks', v_checks);
end;
$$;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to service_role;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to authenticated, service_role;

create table "better_supabase".import_sources (
  "id" text primary key,
  "label_key" text not null,
  "description_key" text not null,
  "file_types" text[] not null default '{}',
  "entities" text[] not null default '{}',
  "docs_link" text
);
alter table "better_supabase".import_sources enable row level security;
revoke all on "better_supabase".import_sources from public, anon, authenticated;
grant all on "better_supabase".import_sources to service_role;

create or replace function "better_supabase"."register_import_source"(id text, label_key text, description_key text, file_types text[], entities text[], docs_link text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'not allowed to register an import source' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  insert into "better_supabase".import_sources ("id", "label_key", "description_key", "file_types", "entities", "docs_link")
  values (register_import_source.id, register_import_source.label_key, register_import_source.description_key,
    coalesce(register_import_source.file_types, '{}'), coalesce(register_import_source.entities, '{}'), register_import_source.docs_link)
  on conflict ("id") do update set
    "label_key" = excluded."label_key",
    "description_key" = excluded."description_key",
    "file_types" = excluded."file_types",
    "entities" = excluded."entities",
    "docs_link" = excluded."docs_link";
end;
$$;
revoke execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) from public, anon, authenticated;
grant execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) to service_role;

create or replace function "better_supabase"."list_import_sources"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s."id", 'labelKey', s."label_key", 'descriptionKey', s."description_key",
    'fileTypes', s."file_types", 'entities', s."entities", 'docsLink', s."docs_link"
  ) order by s."id"), '[]'::jsonb)
  from "better_supabase".import_sources s
$$;
revoke execute on function "better_supabase"."list_import_sources"() from public, anon;
grant execute on function "better_supabase"."list_import_sources"() to authenticated, service_role;

-- Every run of the tenant, whoever started it: the CLI, an API or the UI.
-- Needs the permission that lists the tenant's runs.
create or replace function "better_supabase"."list_import_source_runs"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_source_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', r."id", 'source', r."source", 'status', r."status", 'createdAt', r."created_at"
    ) order by r."created_at" desc), '[]'::jsonb)
    from "better_supabase"."import_runs" r
    where r."tenant_id" = list_import_source_runs.tenant
      and (list_import_source_runs.source is null or r."source" = list_import_source_runs.source)
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_source_runs"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_import_source_runs"(uuid, text) to authenticated, service_role;


-- Writes the items of one entity: an unknown key inserts, an equal hash is
-- unchanged and writes nothing, a changed hash updates unless the row changed
-- after the last import (conflicted). Returns the counts and the item errors.
create or replace function "better_supabase"."import_apply_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_apply_batch.run;
  v_entity text := import_apply_batch.entity;
  v_items jsonb := import_apply_batch.items;
  v_run "better_supabase"."import_runs";
  v_item jsonb;
  v_call jsonb;
  v_key text;
  v_scope text;
  v_data jsonb;
  v_hash text;
  v_source_at timestamptz;
  v_diff jsonb := '[]'::jsonb;
  v_rec "better_supabase"."import_records";
  v_other text;
  v_found boolean;
  v_done boolean;
  v_subject_id text;
  v_subject_type text;
  v_current timestamptz;
  v_owned text;
  v_natural text;
  v_ref_map jsonb := '{}'::jsonb;
  v_resolved jsonb := '{}'::jsonb;
  v_out jsonb;
  v_subjects jsonb;
  v_subject jsonb;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
  v_conflicted integer := 0;
  v_conflict_keys jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_issue text;
  v_message text;
  v_hint text;
  v_isolate boolean := false;
  v_clear_keys text[] := '{}';
  v_known jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_slot text;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if v_entity <> all (array[]::text[]) then
    raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
  end if;
  if jsonb_typeof(v_items) <> 'array' then
    raise exception 'items must be an array of { key, scope, data, refs }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  v_ref_map := '{}'::jsonb;
  v_known := coalesce((
    select jsonb_object_agg(k."scope" || chr(31) || k."external_key", to_jsonb(k))
    from "better_supabase"."import_records" k
    where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
      and k."entity" = v_entity and k."role" = 'primary'
      and (k."scope", k."external_key") in (
        select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(v_items) e
      )
  ), '{}'::jsonb);

  -- Happy path runs the whole batch inside one subtransaction to avoid
  -- exceeding Postgres's 64-entry subtransaction cache; any failure rolls
  -- back and replays row-by-row with per-item isolation.
  loop
    v_diff := '[]'::jsonb;
    v_inserted := 0;
    v_updated := 0;
    v_unchanged := 0;
    v_conflicted := 0;
    v_conflict_keys := '[]'::jsonb;
    v_errors := '[]'::jsonb;
    v_warnings := '[]'::jsonb;
    v_clear_keys := '{}';
    v_seen := '{}'::jsonb;
    begin
      for v_item in
        select e.value from jsonb_array_elements(v_items) e
        order by e.value #>> '{data,orderBy}', e.value #>> '{data,readAt}', e.value ->> 'key'
      loop
        v_issue := null;
        v_key := v_item ->> 'key';
        v_scope := coalesce(v_item ->> 'scope', '');
        v_data := v_item -> 'data';

        if v_key is null or v_key = '' or jsonb_typeof(v_data) is distinct from 'object' then
          v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', 'IMPORT_ITEM_INVALID', 'message', 'an item needs a key and a data object'));
          perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', 'IMPORT_ITEM_INVALID', 'an item needs a key and a data object');
          continue;
        end if;

        

        if not v_isolate then
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
        else
          begin
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
          exception when others then
            get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
            v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
            perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), v_message);
          end;
        end if;
      end loop;

      

      if cardinality(v_clear_keys) > 0 then
        update "better_supabase".import_run_issues i
        set "resolved_at" = now()
        where i."tenant_id" = v_run."tenant_id"
          and i."source" = v_run."source"
          and i."entity" = v_entity
          and i."key" = any (v_clear_keys)
          and i."resolved_at" is null;
      end if;

      exit;
    exception when others then
      if v_isolate then
        raise;
      end if;
      v_isolate := true;
    end;
  end loop;

  perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_warnings);

  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'unchanged', v_unchanged, 'conflicted', v_conflicted, 'errors', v_errors) || case when jsonb_array_length(v_conflict_keys) > 0 then jsonb_build_object('conflictKeys', v_conflict_keys) else '{}'::jsonb end || case when jsonb_array_length(v_diff) > 0 then jsonb_build_object('diff', v_diff) else '{}'::jsonb end || case when jsonb_array_length(v_warnings) > 0 then jsonb_build_object('warnings', v_warnings) else '{}'::jsonb end;
end;
$$;
revoke execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) to service_role;

-- Turns import mode on for the rest of the transaction (ADR 0141): the outbox
-- applies the imports.events policy, the audit log tags entries as
-- integration with the correlation id import:<run> (imports.audit decides rows
-- or one summary per entity) and ctx.importing() guards skip their side
-- effects. The setting is transaction-local and better_supabase.import_run()
-- only reports it to the service role, so no user session can turn it on.
create or replace function "better_supabase"."begin_import_session"(run uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can begin an import session' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  select r."status"::text into v_status from "better_supabase"."import_runs" r where r."id" = begin_import_session.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_status <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  perform set_config('better_supabase.import_run', begin_import_session.run::text, true);
  perform set_config('better_supabase.correlation_id', 'import:' || begin_import_session.run::text, true);
  perform set_config('better_supabase.import_events', '{}', true);
  perform set_config('better_supabase.import_audit', 'rows', true);
  return begin_import_session.run;
end;
$$;
revoke execute on function "better_supabase"."begin_import_session"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."begin_import_session"(uuid) to service_role;

-- The single write path of an import (service role). It begins the import
-- session for its writes and restores the caller's settings afterwards. A dry
-- run writes inside a subtransaction it rolls back, then keeps the counts.
create or replace function "better_supabase"."import_upsert_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_upsert_batch.run;
  v_entity text := import_upsert_batch.entity;
  v_run "better_supabase"."import_runs";
  v_result jsonb;
  v_row jsonb;
  v_name text;
  v_previous jsonb := '{}'::jsonb;
  v_before jsonb;
  v_keys jsonb := '[]'::jsonb;
  -- process_import_dry_run holds every batch of a dry run in one transaction
  -- and records the keys, issues and counts itself after its rollback.
  v_hold boolean := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '') = import_upsert_batch.run::text;
begin
  -- No row lock here: two batches of one run write at the same time, and the
  -- counts update at the end is the only statement that locks the run row.
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  v_hold := v_hold and v_run."dry_run";
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? v_entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = v_run_id
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    raise exception 'an earlier import wave still has open chunks' using errcode = '55000', hint = 'IMPORT_DEPENDENCY_OPEN';
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    v_previous := v_previous || jsonb_build_object(v_name, coalesce(current_setting(v_name, true), ''));
  end loop;
  perform "better_supabase"."begin_import_session"(v_run_id);

  if v_hold then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
    v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
    v_result := v_result || jsonb_build_object('keys', v_keys);
  elsif v_run."dry_run" then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    begin
      v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
      v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
      raise exception 'dry run' using errcode = 'BSDRY';
    exception when sqlstate 'BSDRY' then
      null;
    end;
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);
  else
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
  end if;
  if not v_hold then

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    perform set_config(v_name, v_previous ->> v_name, true);
  end loop;

  if not v_hold then
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
  end if;
  return v_result || jsonb_build_object('dryRun', v_run."dry_run");
end;
$$;
revoke execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) to service_role;

-- Bulk external key to subject. keys is an array of text, or of { key, scope,
-- role }; a scope that aliases another resolves through it.
create or replace function "better_supabase"."import_resolve"(run uuid, entity text, keys jsonb)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = import_resolve.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if jsonb_typeof(import_resolve.keys) <> 'array' then
    raise exception 'keys must be an array' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('key', q.key, 'scope', q.scope, 'role', q.role, 'subjectType', m."subject_type", 'subjectId', m."subject_id") order by q.ord)
    from (
      select k.ord,
        case when jsonb_typeof(k.value) = 'string' then k.value #>> '{}' else k.value ->> 'key' end as key,
        case when jsonb_typeof(k.value) = 'string' then '' else coalesce(k.value ->> 'scope', '') end as scope,
        case when jsonb_typeof(k.value) = 'string' then 'primary' else coalesce(k.value ->> 'role', 'primary') end as role
      from jsonb_array_elements(import_resolve.keys) with ordinality k(value, ord)
    ) q
    join lateral (
      select d."subject_type" as "subject_type", d."subject_id" as "subject_id", 0 as preference
      from "better_supabase"."import_dry_run_keys" d
      where v_run."dry_run" and d."run_id" = import_resolve.run and d."entity" = import_resolve.entity
        and d."external_key" = q.key and d."scope" = q.scope and q.role = 'primary'
        and d."action" <> 'error' and d."subject_id" is not null
      union all
      (select x."subject_type", x."subject_id", 1
      from "better_supabase"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source"
        and x."entity" = import_resolve.entity and x."external_key" = q.key and x."role" = q.role
        and (x."scope" = q.scope or x."scope" in (
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = q.scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? import_resolve.entity)
        ))
      order by (x."scope" = q.scope) desc
      limit 1)
      order by 3
      limit 1
    ) m on true
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) to service_role;

-- Closes a run that wrote through import_upsert_batch. A full run marks the
-- records of its entities it didn't see, and never deletes them.
create or replace function "better_supabase"."finish_import_run"(run uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := finish_import_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_missing integer;
  v_total integer := 0;
  v_counts jsonb;
  v_outcome text := 'completed';
  v_expected integer;
  v_applied integer;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if exists (select 1 from "better_supabase"."import_chunks" c where c."run_id" = v_run_id and c."status" <> 'done') then
    raise exception 'the import has chunks that are not done' using errcode = 'PT409', hint = 'IMPORT_CHUNKS_OPEN';
  end if;
  v_counts := v_run."counts";

  if v_run."full" then
    for v_entity in select k.key from jsonb_object_keys(v_run."counts") k(key) loop
      select count(*)::integer into v_missing from "better_supabase"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
        and x."role" = 'primary' and x."last_run_id" <> v_run_id
        and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      if not v_run."dry_run" then
        update "better_supabase"."import_records" x set "went_missing_at" = coalesce(x."went_missing_at", now())
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
          and x."last_run_id" <> v_run_id
          and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      end if;
      v_counts := jsonb_set(v_counts, array[v_entity, 'missing'], to_jsonb(v_missing));
    end loop;
  end if;

  if v_run."plan" is not null and jsonb_typeof(v_run."plan") = 'object' then
    -- The plan's entity counts; waves and unordered are its other keys.
    for v_entity in select k.key from jsonb_each(v_run."plan") k where jsonb_typeof(k.value) = 'number' loop
      v_expected := coalesce((v_run."plan" ->> v_entity)::integer, 0);
      v_applied := coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'unchanged')::integer, 0);
      if v_applied < v_expected then
        v_outcome := 'incomplete';
        v_counts := jsonb_set(coalesce(v_counts, '{}'::jsonb), array[v_entity, 'missing'], to_jsonb(v_expected - v_applied), true);
      end if;
    end loop;
  end if;
  if v_outcome = 'completed' and (
    jsonb_array_length(coalesce(v_run."errors", '[]'::jsonb)) > 0
    or exists (
      select 1 from jsonb_each(coalesce(v_counts, '{}'::jsonb)) v_entity_counts(key, value)
      where coalesce((v_entity_counts.value ->> 'conflicted')::integer, 0) > 0
    )
  ) then
    v_outcome := 'completed_with_issues';
  end if;

  update "better_supabase"."import_runs" r set "status" = 'completed', "outcome" = v_outcome, "finished_at" = now(), "counts" = v_counts
  where r."id" = v_run_id;

  if not v_run."dry_run" then
    for v_entity in select k.key from jsonb_object_keys(v_counts) k(key) loop
      v_total := v_total + coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0) + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0);
      null;
    end loop;
    null;
  else
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = v_run_id;
  end if;
  return v_counts;
end;
$$;
revoke execute on function "better_supabase"."finish_import_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import_run"(uuid) to service_role;

create or replace function "better_supabase"."heartbeat_import_run"(run uuid, seconds integer default 30)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_until timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can heartbeat an import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_runs" r set "heartbeat_at" = now(), "lease_expires_at" = now() + make_interval(secs => greatest(heartbeat_import_run.seconds, 1))
  where r."id" = heartbeat_import_run.run and r."status" = 'running'
  returning r."lease_expires_at" into v_until;
  if v_until is null then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  return v_until;
end;
$$;
revoke execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) to service_role;

create or replace function "better_supabase"."import_ensure_ref"(tenant uuid, kind text, key text, defaults jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_created boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can ensure an import ref' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if import_ensure_ref.kind is null or import_ensure_ref.key is null or import_ensure_ref.key = '' then
    raise exception 'a ref needs a kind and a key' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select r."id" into v_id from "better_supabase".import_refs r
  where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
  if v_id is null then
    insert into "better_supabase".import_refs ("tenant_id", "kind", "key", "payload")
    values (import_ensure_ref.tenant, import_ensure_ref.kind, import_ensure_ref.key, coalesce(import_ensure_ref.defaults, '{}'::jsonb))
    on conflict ("tenant_id", "kind", "key") do nothing
    returning "id" into v_id;
    v_created := v_id is not null;
    if v_id is null then
      select r."id" into v_id from "better_supabase".import_refs r
      where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
    end if;
  end if;
  return jsonb_build_object(
    'id', v_id,
    'created', v_created,
    'warnings', case when v_created then jsonb_build_array(jsonb_build_object('code', 'IMPORT_REF_CREATED', 'kind', import_ensure_ref.kind, 'key', import_ensure_ref.key)) else '[]'::jsonb end
  );
end;
$$;
revoke execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) to service_role;

create or replace function "better_supabase"."import_entities"()
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select array[]::text[] $$;
revoke execute on function "better_supabase"."import_entities"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_entities"() to service_role;


create or replace function "better_supabase"."rebase_import_records"(tenant uuid, source text, entities text[] default null, keys text[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can rebase import records' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_records" x
  set "subject_imported_updated_at" = coalesce((null), x."subject_imported_updated_at"),
      "owned_hash" = coalesce((null), x."owned_hash")
  where x."tenant_id" = rebase_import_records.tenant
    and x."source" = rebase_import_records.source
    and (rebase_import_records.entities is null or x."entity" = any (rebase_import_records.entities))
    and (rebase_import_records.keys is null or x."external_key" = any (rebase_import_records.keys));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) to service_role;


-- Queues one job per chunk of an entity's items, so a worker writes a large
-- import in batches; the dedupe key makes a retry harmless.
create or replace function "better_supabase"."enqueue_import_chunks"(run uuid, entity text, chunks integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_chunk integer;
  v_failed integer[];
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = enqueue_import_chunks.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if enqueue_import_chunks.chunks is null or enqueue_import_chunks.chunks < 1 then
    raise exception 'chunks must be at least 1' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select coalesce(array_agg(x."chunk"), '{}') into v_failed from "better_supabase"."import_chunks" x
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed';
  -- A failed chunk that still has its items goes back to pending, with a new
  -- job, so a retry reaches it.
  update "better_supabase"."import_chunks" x set "status" = 'pending', "claimed_at" = null,
    "done_at" = null, "result" = null
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed' and x."items" is not null;
  for v_chunk in 0 .. enqueue_import_chunks.chunks - 1 loop
    if v_chunk = any (v_failed) then
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text || ':retry:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    else
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text, dedupe_running => false);
    end if;
  end loop;
  return enqueue_import_chunks.chunks;
end;
$$;
revoke execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) to service_role;

-- Stores the items of one chunk of an entity, ready for a worker. Storing a chunk
-- again before it is done replaces its items; a done chunk is left as it is and
-- the answer is false.
create or replace function "better_supabase"."store_import_chunk"(run uuid, entity text, chunk integer, items jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = store_import_chunk.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."staging_closed_at" is not null then
    raise exception 'the import''s staging is closed; no more chunks are taken' using errcode = 'PT409', hint = 'IMPORT_STAGING_CLOSED';
  end if;
  if store_import_chunk.chunk is null or store_import_chunk.chunk < 0 or jsonb_typeof(store_import_chunk.items) is distinct from 'array' then
    raise exception 'a chunk has a number from 0 and an array of items' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  insert into "better_supabase"."import_chunks" ("run_id", "tenant_id", "entity", "chunk", "items")
  values (store_import_chunk.run, v_run."tenant_id", store_import_chunk.entity, store_import_chunk.chunk, store_import_chunk.items)
  on conflict ("run_id", "entity", "chunk") do update
    set "items" = excluded."items", "status" = 'pending', "claimed_at" = null, "result" = null, "done_at" = null
    where "better_supabase"."import_chunks"."status" <> 'done';
  return found;
end;
$$;
revoke execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- Marks a chunk failed with the message a worker gives, so a run can report it
-- instead of retrying it forever. Storing the chunk again makes it pending. A done
-- chunk stays done and the answer is false. A final failure (the queue's last
-- attempt) also fails the run with the chunk's message.

create or replace function "better_supabase"."fail_import_chunk"(run uuid, entity text, chunk integer, message text, final boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_message text := left(coalesce(fail_import_chunk.message, ''), 500);
begin
  update "better_supabase"."import_chunks" x set "status" = 'failed', "done_at" = now(),
    "result" = jsonb_build_object('failed', true, 'message', v_message)
  where x."run_id" = fail_import_chunk.run and x."entity" = fail_import_chunk.entity
    and x."chunk" = fail_import_chunk.chunk and x."status" in ('pending', 'claimed', 'failed');
  if not found then
    return false;
  end if;
  if coalesce(fail_import_chunk.final, false) then
    update "better_supabase"."import_runs" r set "status" = 'failed', "outcome" = 'failed', "finished_at" = now(),
      "errors" = r."errors" || jsonb_build_array(jsonb_build_object(
        'entity', fail_import_chunk.entity, 'key', null, 'code', 'IMPORT_CHUNK_FAILED',
        'message', 'chunk ' || fail_import_chunk.chunk::text || ': ' || v_message))
    where r."id" = fail_import_chunk.run and r."status" in ('pending', 'running');
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) to service_role;

-- Takes a pending chunk, or one whose claim is older than lease seconds (a worker
-- that died), and returns { entity, chunk, items }. Null when the chunk is done,
-- missing or held by a live worker. Rows another worker holds are skipped, not waited for.
create or replace function "better_supabase"."claim_import_chunk"(run uuid, entity text, chunk integer, lease integer default 300)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_items jsonb;
begin
  with pick as (
    select x."run_id", x."entity", x."chunk"
    from "better_supabase"."import_chunks" x
    where x."run_id" = claim_import_chunk.run and x."entity" = claim_import_chunk.entity and x."chunk" = claim_import_chunk.chunk
      and x."items" is not null
      and (x."status" = 'pending' or (x."status" = 'claimed' and x."claimed_at" < now() - make_interval(secs => greatest(claim_import_chunk.lease, 1))))
    for update skip locked
  )
  update "better_supabase"."import_chunks" x set "status" = 'claimed', "claimed_at" = now()
  from pick
  where x."run_id" = pick."run_id" and x."entity" = pick."entity" and x."chunk" = pick."chunk"
  returning x."items" into v_items;
  if v_items is null then
    return null;
  end if;
  return jsonb_build_object('entity', claim_import_chunk.entity, 'chunk', claim_import_chunk.chunk, 'items', v_items);
end;
$$;
revoke execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) to service_role;

-- Marks a claimed chunk done and keeps what its batch answered. Its items are
-- written, so they are dropped.
create or replace function "better_supabase"."complete_import_chunk"(run uuid, entity text, chunk integer, result jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = complete_import_chunk.result, "items" = null
  where x."run_id" = complete_import_chunk.run and x."entity" = complete_import_chunk.entity
    and x."chunk" = complete_import_chunk.chunk and x."status" = 'claimed';
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- One worker step: claim the chunk, write it with import_upsert_batch and mark it
-- done, in one transaction, so a failure leaves the chunk pending for the next try.
-- A chunk that is done answers what its batch answered; one that is missing or
-- held by another worker, or of a run that is not running, answers { skipped: true };
-- one marked failed answers { failed: true, message }. A chunk whose earlier wave
-- is still open is queued again with a delay and answers { waiting: true }.
create or replace function "better_supabase"."process_import_chunk"(run uuid, entity text, chunk integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_done jsonb;
  v_claim jsonb;
  v_result jsonb;
begin
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'done';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('done', true);
  end if;
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'failed';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('failed', true);
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = process_import_chunk.run;
  if not found or v_run."status" <> 'running' then
    return jsonb_build_object('skipped', true);
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? process_import_chunk.entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = process_import_chunk.run
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', process_import_chunk.run, 'entity', process_import_chunk.entity, 'chunk', process_import_chunk.chunk), delay => 10, dedupe_key => process_import_chunk.run::text || ':' || process_import_chunk.entity || ':' || process_import_chunk.chunk::text || ':wait:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    return jsonb_build_object('waiting', true);
  end if;
  v_claim := "better_supabase"."claim_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk);
  if v_claim is null then
    return jsonb_build_object('skipped', true);
  end if;
  v_result := "better_supabase"."import_upsert_batch"(process_import_chunk.run, process_import_chunk.entity, v_claim -> 'items');
  perform "better_supabase"."complete_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk, v_result);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) to service_role;

-- How many chunks of a run are pending, claimed and done, so a caller knows when to
-- finish the run.
create or replace function "better_supabase"."import_chunk_progress"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'pending', count(*) filter (where x."status" = 'pending'),
    'claimed', count(*) filter (where x."status" = 'claimed'),
    'done', count(*) filter (where x."status" = 'done'),
    'failed', count(*) filter (where x."status" = 'failed'),
    'stagingClosed', exists (
      select 1 from "better_supabase"."import_runs" r
      where r."id" = import_chunk_progress.run and r."staging_closed_at" is not null)
  )
  from "better_supabase"."import_chunks" x
  where x."run_id" = import_chunk_progress.run
$$;
revoke execute on function "better_supabase"."import_chunk_progress"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_progress"(uuid) to service_role;

-- Marks that every chunk of a run is stored: store_import_chunk refuses new
-- ones with IMPORT_STAGING_CLOSED, and with chunks.requireClosedStaging
-- finish_import_run waits for it. Closing again keeps the first time; a run
-- that is not pending or running answers IMPORT_RUN_NOT_RUNNING.
create or replace function "better_supabase"."close_import_staging"(run uuid)
returns timestamptz
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = close_import_staging.run for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "staging_closed_at" = coalesce(r."staging_closed_at", now())
  where r."id" = close_import_staging.run
  returning r."staging_closed_at" into v_run."staging_closed_at";
  return v_run."staging_closed_at";
end;
$$;
revoke execute on function "better_supabase"."close_import_staging"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."close_import_staging"(uuid) to service_role;

-- Writes every pending chunk of a dry run in one transaction and rolls it back
-- at the end, so a later entity resolves the rows an earlier one would create
-- (ADR 1294). Store all chunks first; the call is as long as the whole import.
-- It locks the run and its chunks for the whole call, so a second call waits
-- and a queue worker's process_import_chunk skips them; don't also enqueue the
-- chunks of a dry run.
create or replace function "better_supabase"."process_import_dry_run"(run uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := process_import_dry_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_chunk record;
  v_result jsonb;
  v_keys jsonb;
  v_row jsonb;
  v_entry jsonb;
  v_found jsonb := '[]'::jsonb;
  v_message text;
  v_hint text;
  v_processed integer := 0;
  v_failed integer := 0;
  v_previous text := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '');
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not v_run."dry_run" then
    raise exception 'only a dry run writes its chunks in one rolled-back transaction' using errcode = '22023', hint = 'IMPORT_NOT_DRY_RUN';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;

  -- A chunk a worker claimed within the default lease is still being written
  -- in another transaction, so its rows would be missing here.
  if exists (
    select 1 from "better_supabase"."import_chunks" x
    where x."run_id" = v_run_id and x."status" = 'claimed'
      and x."claimed_at" >= now() - interval '300 seconds'
  ) then
    raise exception 'a worker holds a chunk of this dry run; process a dry run with process_import_dry_run only' using errcode = 'PT409', hint = 'IMPORT_DRY_RUN_BUSY';
  end if;
  -- Locked outside the rolled-back block, so the locks outlive its rollback.
  perform 1 from "better_supabase"."import_chunks" x
  where x."run_id" = v_run_id and x."status" in ('pending', 'claimed') and x."items" is not null
  for update;

  perform set_config('better_supabase.import_dry_run_hold', v_run_id::text, true);
  begin
    for v_chunk in
      select x."entity" as entity, x."chunk" as chunk
      from "better_supabase"."import_chunks" x
      left join lateral (
        select w.n from jsonb_array_elements(case when jsonb_typeof(v_run."plan" -> 'waves') = 'array' then v_run."plan" -> 'waves' else '[]'::jsonb end) with ordinality as w(wave, n)
        where w.wave ? x."entity"
        limit 1
      ) wave on true
      left join lateral (
        select min(o."created_at") as first_at from "better_supabase"."import_chunks" o
        where o."run_id" = v_run_id and o."entity" = x."entity"
      ) staged on true
      where x."run_id" = v_run_id and x."status" = 'pending' and x."items" is not null
      order by wave.n nulls last, staged.first_at, x."entity", x."chunk"
    loop
      begin
        v_result := "better_supabase"."process_import_chunk"(v_run_id, v_chunk.entity, v_chunk.chunk);
        v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'result', v_result));
      exception when others then
        get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
        -- A chunk whose earlier wave failed stays pending.
        if v_hint is distinct from 'IMPORT_DEPENDENCY_OPEN' then
          v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'failed', true, 'message', v_message));
        end if;
      end;
    end loop;
    raise exception 'dry run' using errcode = 'BSDRY';
  exception when sqlstate 'BSDRY' then
    null;
  end;
  perform set_config('better_supabase.import_dry_run_hold', v_previous, true);

  for v_entry in select e.value from jsonb_array_elements(v_found) e loop
    v_entity := v_entry ->> 'entity';
    if coalesce((v_entry ->> 'failed')::boolean, false) then
      perform "better_supabase"."fail_import_chunk"(v_run_id, v_entity, (v_entry ->> 'chunk')::integer, v_entry ->> 'message');
      v_failed := v_failed + 1;
      continue;
    end if;
    v_result := v_entry -> 'result';
    if coalesce((v_result ->> 'skipped')::boolean, false) then
      continue;
    end if;
    v_keys := coalesce(v_result -> 'keys', '[]'::jsonb);
    v_result := v_result - 'keys';
    update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = v_result, "items" = null, "claimed_at" = null
    where x."run_id" = v_run_id and x."entity" = v_entity and x."chunk" = (v_entry ->> 'chunk')::integer
      and x."status" in ('pending', 'claimed');
    if not found then
      continue;
    end if;
    
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
    v_processed := v_processed + 1;
  end loop;

  return jsonb_build_object('processed', v_processed, 'failed', v_failed,
    'counts', (select r."counts" from "better_supabase"."import_runs" r where r."id" = v_run_id));
end;
$$;
revoke execute on function "better_supabase"."process_import_dry_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_dry_run"(uuid) to service_role;

-- The imports job of maintenance(): drops the items of chunks whose run ended
-- and of failed chunks older than keepFailedItems.
create or replace function "better_supabase"."import_chunk_maintenance"()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_canceled integer := 0;
  v_failed integer := 0;
  v_cleared integer;
  v_stale "better_supabase"."import_runs";
begin
  update "better_supabase"."import_chunks" x set "items" = null
  where x."items" is not null
    and (x."run_id" in (
        select r."id" from "better_supabase"."import_runs" r
        where r."status" in ('completed', 'canceled')
          or (r."status" = 'failed' and r."finished_at" < now() - interval '7 days'))
      or (x."status" = 'failed' and x."done_at" < now() - interval '7 days'));
  get diagnostics v_cleared = row_count;
  return jsonb_build_object('cleared', v_cleared, 'canceled', v_canceled, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."import_chunk_maintenance"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_maintenance"() to service_role;

-- Clears the content hash of the records of a source (and entity) that a run of
-- another mapper version last wrote, so the next import treats them as changed and
-- rewrites them through their target (a row a user changed since stays as it is, as
-- for any changed hash). Returns how many records it cleared.
create or replace function "better_supabase"."reapply_import_records"(tenant uuid, source text, mapper_version text, entity text default null)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  update "better_supabase"."import_records" x set "content_hash" = ''
  where x."tenant_id" = reapply_import_records.tenant and x."source" = reapply_import_records.source
    and (reapply_import_records.entity is null or x."entity" = reapply_import_records.entity)
    and x."content_hash" <> ''
    and (select r."mapper_version" from "better_supabase"."import_runs" r where r."id" = x."last_run_id") is distinct from reapply_import_records.mapper_version;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) to service_role;

-- The record map of a source as { entity, scope, key, role, hash, subjectType,
-- subjectId }, one object per record in key order, so a caller can compare what the
-- source sends with what was imported without reading the rows.
create or replace function "better_supabase"."export_import_hashes"(tenant uuid, source text, entity text default null)
returns setof jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('entity', x."entity", 'scope', x."scope", 'key', x."external_key", 'role', x."role",
    'hash', x."content_hash", 'subjectType', x."subject_type", 'subjectId', x."subject_id")
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes.tenant and x."source" = export_import_hashes.source
    and (export_import_hashes.entity is null or x."entity" = export_import_hashes.entity)
  order by x."entity", x."scope", x."external_key", x."role"
$$;
revoke execute on function "better_supabase"."export_import_hashes"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes"(uuid, text, text) to service_role;

-- Keyset-paginated record map of a source as typed columns, avoiding jsonb
-- construction and unbounded scans on large imports.
create or replace function "better_supabase"."export_import_hashes_page"(
  p_tenant_id uuid,
  p_source text,
  p_entity text default null,
  p_role text default null,
  p_after_entity text default null,
  p_after_scope text default null,
  p_after_key text default null,
  p_limit integer default 1000
)
returns table (
  entity text,
  scope text,
  external_key text,
  role text,
  content_hash text,
  subject_type text,
  subject_id text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    x."entity" as entity,
    x."scope" as scope,
    x."external_key" as external_key,
    x."role" as role,
    x."content_hash" as content_hash,
    x."subject_type" as subject_type,
    x."subject_id" as subject_id
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes_page.p_tenant_id
    and x."source" = export_import_hashes_page.p_source
    and (export_import_hashes_page.p_entity is null or x."entity" = export_import_hashes_page.p_entity)
    and (export_import_hashes_page.p_role is null or x."role" = export_import_hashes_page.p_role)
    and (
      export_import_hashes_page.p_after_entity is null
      or (x."entity", x."scope", x."external_key") > (
        export_import_hashes_page.p_after_entity,
        coalesce(export_import_hashes_page.p_after_scope, ''),
        coalesce(export_import_hashes_page.p_after_key, '')
      )
    )
  order by x."entity", x."scope", x."external_key", x."role"
  limit least(greatest(coalesce(export_import_hashes_page.p_limit, 1000), 1), 10000)
$$;
revoke execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."import_runs" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."import_records" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- blocks.imports.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."start_import_run"(tenant uuid, source text, options jsonb default '{}'::jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."start_import_run"($1, $2, $3) $$;
revoke execute on function "api"."start_import_run"(uuid, text, jsonb) from public, anon;
grant execute on function "api"."start_import_run"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."start_import"(tenant uuid, source text, mapping jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."start_import"($1, $2, $3) $$;
revoke execute on function "api"."start_import"(uuid, text, jsonb) from public, anon;
grant execute on function "api"."start_import"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."get_import_run"(id uuid, include_details boolean default true)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_import_run"($1, $2) $$;
revoke execute on function "api"."get_import_run"(uuid, boolean) from public, anon;
grant execute on function "api"."get_import_run"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."list_import_runs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_import_runs"($1, $2) $$;
revoke execute on function "api"."list_import_runs"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_import_runs"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."cancel_import_run"(id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."cancel_import_run"($1) $$;
revoke execute on function "api"."cancel_import_run"(uuid) from public, anon;
grant execute on function "api"."cancel_import_run"(uuid) to authenticated, service_role;

create or replace function "api"."mark_import_running"(id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."mark_import_running"($1) $$;
revoke execute on function "api"."mark_import_running"(uuid) from public, anon, authenticated;
grant execute on function "api"."mark_import_running"(uuid) to service_role;

create or replace function "api"."finish_import"(id uuid, status text, count integer, error text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."finish_import"($1, $2, $3, $4) $$;
revoke execute on function "api"."finish_import"(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function "api"."finish_import"(uuid, text, integer, text) to service_role;

create or replace function "api"."import_note_issue"(run uuid, entity text, key text, kind text, code text, message text)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_note_issue"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."import_note_issue"(uuid, text, text, text, text, text) from public, anon, authenticated;
grant execute on function "api"."import_note_issue"(uuid, text, text, text, text, text) to service_role;

create or replace function "api"."import_note_warnings"(run uuid, entity text, warnings jsonb)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_note_warnings"($1, $2, $3) $$;
revoke execute on function "api"."import_note_warnings"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."import_note_warnings"(uuid, text, jsonb) to service_role;

create or replace function "api"."list_import_issues"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_import_issues"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_import_issues"(uuid, text, integer, text) from public, anon;
grant execute on function "api"."list_import_issues"(uuid, text, integer, text) to authenticated, service_role;

create or replace function "api"."list_import_conflicts"(run uuid, entity text default null, after text default null, row_limit integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_import_conflicts"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_import_conflicts"(uuid, text, text, integer) from public, anon;
grant execute on function "api"."list_import_conflicts"(uuid, text, text, integer) to authenticated, service_role;

create or replace function "api"."list_import_diff"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_import_diff"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_import_diff"(uuid, text, integer, text) from public, anon;
grant execute on function "api"."list_import_diff"(uuid, text, integer, text) to authenticated, service_role;

create or replace function "api"."resolve_import_conflict"(tenant uuid, source text, entity text, key text, action text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."resolve_import_conflict"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon;
grant execute on function "api"."resolve_import_conflict"(uuid, text, text, text, text) to authenticated, service_role;

create or replace function "api"."import_integrity"(tenant uuid, source text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."import_integrity"($1, $2) $$;
revoke execute on function "api"."import_integrity"(uuid, text) from public, anon;
grant execute on function "api"."import_integrity"(uuid, text) to authenticated, service_role;

create or replace function "api"."register_import_source"(id text, label_key text, description_key text, file_types text[], entities text[], docs_link text default null)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."register_import_source"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."register_import_source"(text, text, text, text[], text[], text) from public, anon, authenticated;
grant execute on function "api"."register_import_source"(text, text, text, text[], text[], text) to service_role;

create or replace function "api"."list_import_sources"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_import_sources"() $$;
revoke execute on function "api"."list_import_sources"() from public, anon;
grant execute on function "api"."list_import_sources"() to authenticated, service_role;

create or replace function "api"."list_import_source_runs"(tenant uuid, source text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_import_source_runs"($1, $2) $$;
revoke execute on function "api"."list_import_source_runs"(uuid, text) from public, anon;
grant execute on function "api"."list_import_source_runs"(uuid, text) to authenticated, service_role;

create or replace function "api"."import_apply_batch"(run uuid, entity text, items jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_apply_batch"($1, $2, $3) $$;
revoke execute on function "api"."import_apply_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."import_apply_batch"(uuid, text, jsonb) to service_role;

create or replace function "api"."begin_import_session"(run uuid)
returns uuid
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."begin_import_session"($1) $$;
revoke execute on function "api"."begin_import_session"(uuid) from public, anon, authenticated;
grant execute on function "api"."begin_import_session"(uuid) to service_role;

create or replace function "api"."import_upsert_batch"(run uuid, entity text, items jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_upsert_batch"($1, $2, $3) $$;
revoke execute on function "api"."import_upsert_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."import_upsert_batch"(uuid, text, jsonb) to service_role;

create or replace function "api"."import_resolve"(run uuid, entity text, keys jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."import_resolve"($1, $2, $3) $$;
revoke execute on function "api"."import_resolve"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."import_resolve"(uuid, text, jsonb) to service_role;

create or replace function "api"."finish_import_run"(run uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."finish_import_run"($1) $$;
revoke execute on function "api"."finish_import_run"(uuid) from public, anon, authenticated;
grant execute on function "api"."finish_import_run"(uuid) to service_role;

create or replace function "api"."heartbeat_import_run"(run uuid, seconds integer default 30)
returns timestamptz
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."heartbeat_import_run"($1, $2) $$;
revoke execute on function "api"."heartbeat_import_run"(uuid, integer) from public, anon, authenticated;
grant execute on function "api"."heartbeat_import_run"(uuid, integer) to service_role;

create or replace function "api"."import_ensure_ref"(tenant uuid, kind text, key text, defaults jsonb default '{}'::jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_ensure_ref"($1, $2, $3, $4) $$;
revoke execute on function "api"."import_ensure_ref"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."import_ensure_ref"(uuid, text, text, jsonb) to service_role;

create or replace function "api"."import_entities"()
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."import_entities"() $$;
revoke execute on function "api"."import_entities"() from public, anon, authenticated;
grant execute on function "api"."import_entities"() to service_role;

create or replace function "api"."rebase_import_records"(tenant uuid, source text, entities text[] default null, keys text[] default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."rebase_import_records"($1, $2, $3, $4) $$;
revoke execute on function "api"."rebase_import_records"(uuid, text, text[], text[]) from public, anon, authenticated;
grant execute on function "api"."rebase_import_records"(uuid, text, text[], text[]) to service_role;

create or replace function "api"."enqueue_import_chunks"(run uuid, entity text, chunks integer)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."enqueue_import_chunks"($1, $2, $3) $$;
revoke execute on function "api"."enqueue_import_chunks"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "api"."enqueue_import_chunks"(uuid, text, integer) to service_role;

create or replace function "api"."store_import_chunk"(run uuid, entity text, chunk integer, items jsonb)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."store_import_chunk"($1, $2, $3, $4) $$;
revoke execute on function "api"."store_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "api"."store_import_chunk"(uuid, text, integer, jsonb) to service_role;

create or replace function "api"."fail_import_chunk"(run uuid, entity text, chunk integer, message text, final boolean default false)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fail_import_chunk"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."fail_import_chunk"(uuid, text, integer, text, boolean) from public, anon, authenticated;
grant execute on function "api"."fail_import_chunk"(uuid, text, integer, text, boolean) to service_role;

create or replace function "api"."claim_import_chunk"(run uuid, entity text, chunk integer, lease integer default 300)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."claim_import_chunk"($1, $2, $3, $4) $$;
revoke execute on function "api"."claim_import_chunk"(uuid, text, integer, integer) from public, anon, authenticated;
grant execute on function "api"."claim_import_chunk"(uuid, text, integer, integer) to service_role;

create or replace function "api"."complete_import_chunk"(run uuid, entity text, chunk integer, result jsonb)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_import_chunk"($1, $2, $3, $4) $$;
revoke execute on function "api"."complete_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "api"."complete_import_chunk"(uuid, text, integer, jsonb) to service_role;

create or replace function "api"."process_import_chunk"(run uuid, entity text, chunk integer)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."process_import_chunk"($1, $2, $3) $$;
revoke execute on function "api"."process_import_chunk"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "api"."process_import_chunk"(uuid, text, integer) to service_role;

create or replace function "api"."import_chunk_progress"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."import_chunk_progress"($1) $$;
revoke execute on function "api"."import_chunk_progress"(uuid) from public, anon, authenticated;
grant execute on function "api"."import_chunk_progress"(uuid) to service_role;

create or replace function "api"."close_import_staging"(run uuid)
returns timestamptz
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."close_import_staging"($1) $$;
revoke execute on function "api"."close_import_staging"(uuid) from public, anon, authenticated;
grant execute on function "api"."close_import_staging"(uuid) to service_role;

create or replace function "api"."process_import_dry_run"(run uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."process_import_dry_run"($1) $$;
revoke execute on function "api"."process_import_dry_run"(uuid) from public, anon, authenticated;
grant execute on function "api"."process_import_dry_run"(uuid) to service_role;

create or replace function "api"."import_chunk_maintenance"()
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_chunk_maintenance"() $$;
revoke execute on function "api"."import_chunk_maintenance"() from public, anon, authenticated;
grant execute on function "api"."import_chunk_maintenance"() to service_role;

create or replace function "api"."reapply_import_records"(tenant uuid, source text, mapper_version text, entity text default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reapply_import_records"($1, $2, $3, $4) $$;
revoke execute on function "api"."reapply_import_records"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "api"."reapply_import_records"(uuid, text, text, text) to service_role;

create or replace function "api"."export_import_hashes"(tenant uuid, source text, entity text default null)
returns setof jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."export_import_hashes"($1, $2, $3) $$;
revoke execute on function "api"."export_import_hashes"(uuid, text, text) from public, anon, authenticated;
grant execute on function "api"."export_import_hashes"(uuid, text, text) to service_role;

create or replace function "api"."export_import_hashes_page"(p_tenant_id uuid, p_source text, p_entity text default null, p_role text default null, p_after_entity text default null, p_after_scope text default null, p_after_key text default null, p_limit integer default 1000)
returns table (
  entity text,
  scope text,
  external_key text,
  role text,
  content_hash text,
  subject_type text,
  subject_id text
)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."export_import_hashes_page"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) from public, anon, authenticated;
grant execute on function "api"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block-data imports
-- @bsb-hash sha256:b3b70731ac2580c40b791bbb3edbc34cb118577647dc2108cf4866a587c981b2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('imports', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block imports@4 managed
-- @bsb-hash sha256:8d0c7070c20dd37586e4316bb352211f120efc6ac8e56badb14d2bed582379ad
-- Import runs and the external record map. import_upsert_batch writes items through the targets blocks and the app register, skips equal content, reports rows a user changed since the last import and marks missing keys on full runs. The dry run, parsing and mapping live in TypeScript.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- better_supabase.import_runs is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."import_runs" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."import_runs" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."import_runs" add column if not exists "source" text;
alter table "better_supabase"."import_runs" add column if not exists "status" text not null default 'pending';
alter table "better_supabase"."import_runs" add column if not exists "mapping" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."import_runs" add column if not exists "counts" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."import_runs" add column if not exists "errors" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column if not exists "created_by" uuid;
alter table "better_supabase"."import_runs" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "import_runs_id_idx" on "better_supabase"."import_runs" ("id");
alter table "better_supabase"."import_runs" add column if not exists "dry_run" boolean not null default false;
alter table "better_supabase"."import_runs" add column if not exists "diff" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column if not exists "full" boolean not null default false;
alter table "better_supabase"."import_runs" add column if not exists "input_checksum" text;
alter table "better_supabase"."import_runs" add column if not exists "correlation_id" text;
alter table "better_supabase"."import_runs" add column if not exists "mapper_version" text;
alter table "better_supabase"."import_runs" add column if not exists "scope_aliases" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column if not exists "started_at" timestamptz;
alter table "better_supabase"."import_runs" add column if not exists "finished_at" timestamptz;
alter table "better_supabase"."import_runs" add column if not exists "plan" jsonb;
alter table "better_supabase"."import_runs" add column if not exists "outcome" text;
alter table "better_supabase"."import_runs" add column if not exists "lease_expires_at" timestamptz;
alter table "better_supabase"."import_runs" add column if not exists "heartbeat_at" timestamptz;
alter table "better_supabase"."import_runs" add column if not exists "staging_closed_at" timestamptz;
alter table "better_supabase"."import_runs" enable row level security;
grant select on "better_supabase"."import_runs" to authenticated;
grant all on "better_supabase"."import_runs" to service_role;
create index if not exists "import_runs_tenant_idx" on "better_supabase"."import_runs" ("tenant_id");
-- One pending or running run per organization and source.
create unique index if not exists "import_runs_active_idx" on "better_supabase"."import_runs" ("tenant_id", "source") where "status" in ('pending', 'running');

-- better_supabase.import_records is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."import_records" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."import_records" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."import_records" add column if not exists "source" text;
alter table "better_supabase"."import_records" add column if not exists "scope" text not null default '';
alter table "better_supabase"."import_records" add column if not exists "entity" text;
alter table "better_supabase"."import_records" add column if not exists "external_key" text;
alter table "better_supabase"."import_records" add column if not exists "role" text not null default 'primary';
alter table "better_supabase"."import_records" add column if not exists "subject_type" text;
alter table "better_supabase"."import_records" add column if not exists "subject_id" text;
alter table "better_supabase"."import_records" add column if not exists "content_hash" text;
alter table "better_supabase"."import_records" add column if not exists "first_run_id" uuid;
alter table "better_supabase"."import_records" add column if not exists "last_run_id" uuid;
alter table "better_supabase"."import_records" add column if not exists "subject_imported_updated_at" timestamptz;
alter table "better_supabase"."import_records" add column if not exists "source_updated_at" timestamptz;
alter table "better_supabase"."import_records" add column if not exists "owned_hash" text;
alter table "better_supabase"."import_records" add column if not exists "went_missing_at" timestamptz;
create index if not exists "import_records_id_idx" on "better_supabase"."import_records" ("id");
create index if not exists "import_records_subject_idx" on "better_supabase"."import_records" ("tenant_id", "subject_type", "subject_id");
create index if not exists "import_records_export_hashes_idx" on "better_supabase"."import_records" ("tenant_id", "source", "role", "entity", "scope", "external_key");
alter table "better_supabase"."import_records" add column if not exists "owned_hash" text;
alter table "better_supabase"."import_records" add column if not exists "source_updated_at" timestamptz;
alter table "better_supabase"."import_records" enable row level security;
grant select on "better_supabase"."import_records" to authenticated;
grant all on "better_supabase"."import_records" to service_role;
-- better_supabase.import_refs is the app's table: this block adds only the columns it needs.
alter table "better_supabase".import_refs add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase".import_refs add column if not exists "tenant_id" uuid;
alter table "better_supabase".import_refs add column if not exists "kind" text;
alter table "better_supabase".import_refs add column if not exists "key" text;
alter table "better_supabase".import_refs add column if not exists "payload" jsonb not null default '{}'::jsonb;
alter table "better_supabase".import_refs add column if not exists "created_at" timestamptz not null default now();
create index if not exists "import_refs_id_idx" on "better_supabase".import_refs ("id");
alter table "better_supabase".import_refs enable row level security;
grant all on "better_supabase".import_refs to service_role;

-- better_supabase.import_chunks is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."import_chunks" add column if not exists "run_id" uuid references "better_supabase"."import_runs" ("id") on delete cascade;
alter table "better_supabase"."import_chunks" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."import_chunks" add column if not exists "entity" text;
alter table "better_supabase"."import_chunks" add column if not exists "chunk" integer;
alter table "better_supabase"."import_chunks" add column if not exists "items" jsonb;
alter table "better_supabase"."import_chunks" add column if not exists "status" text not null default 'pending';
alter table "better_supabase"."import_chunks" add column if not exists "result" jsonb;
alter table "better_supabase"."import_chunks" add column if not exists "claimed_at" timestamptz;
alter table "better_supabase"."import_chunks" add column if not exists "done_at" timestamptz;
alter table "better_supabase"."import_chunks" add column if not exists "created_at" timestamptz not null default now();
-- A done chunk keeps its result and drops its items (ADR 1223).
alter table "better_supabase"."import_chunks" enable row level security;
grant all on "better_supabase"."import_chunks" to service_role;
create index if not exists "import_chunks_tenant_idx" on "better_supabase"."import_chunks" ("tenant_id");
create index if not exists "import_chunks_open_idx" on "better_supabase"."import_chunks" ("run_id", "entity") where "status" <> 'done';


-- better_supabase.import_run_issues is the app's table: this block adds only the columns it needs.
alter table "better_supabase".import_run_issues add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase".import_run_issues add column if not exists "run_id" uuid;
alter table "better_supabase".import_run_issues add column if not exists "tenant_id" uuid;
alter table "better_supabase".import_run_issues add column if not exists "source" text;
alter table "better_supabase".import_run_issues add column if not exists "entity" text;
alter table "better_supabase".import_run_issues add column if not exists "key" text;
alter table "better_supabase".import_run_issues add column if not exists "kind" text;
alter table "better_supabase".import_run_issues add column if not exists "code" text;
alter table "better_supabase".import_run_issues add column if not exists "message" text;
alter table "better_supabase".import_run_issues add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase".import_run_issues add column if not exists "resolved_at" timestamptz;
create index if not exists "import_run_issues_id_idx" on "better_supabase".import_run_issues ("id");
create index if not exists import_run_issues_tenant_idx
  on "better_supabase".import_run_issues ("tenant_id");
create index if not exists import_run_issues_open_idx
  on "better_supabase".import_run_issues ("tenant_id", "source", "entity", "key")
  where "resolved_at" is null;
create index if not exists import_run_issues_run_idx
  on "better_supabase".import_run_issues ("run_id", "entity", "created_at", "id");
create index if not exists import_run_issues_page_idx
  on "better_supabase".import_run_issues ("run_id", "created_at", "id");
alter table "better_supabase".import_run_issues enable row level security;
grant all on "better_supabase".import_run_issues to service_role;

-- better_supabase.import_dry_run_keys is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."import_dry_run_keys" add column if not exists "run_id" uuid;
alter table "better_supabase"."import_dry_run_keys" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."import_dry_run_keys" add column if not exists "entity" text;
alter table "better_supabase"."import_dry_run_keys" add column if not exists "scope" text not null default '';
alter table "better_supabase"."import_dry_run_keys" add column if not exists "external_key" text;
alter table "better_supabase"."import_dry_run_keys" add column if not exists "action" text;
alter table "better_supabase"."import_dry_run_keys" add column if not exists "subject_type" text;
alter table "better_supabase"."import_dry_run_keys" add column if not exists "subject_id" text;
alter table "better_supabase"."import_dry_run_keys" add column if not exists "created_at" timestamptz not null default now();
create index if not exists import_dry_run_keys_tenant_idx on "better_supabase"."import_dry_run_keys" ("tenant_id");
alter table "better_supabase"."import_dry_run_keys" enable row level security;
grant all on "better_supabase"."import_dry_run_keys" to service_role;

create or replace function "better_supabase"."start_import_run"(tenant uuid, source text, options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_options jsonb := coalesce(start_import_run.options, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', start_import_run.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if start_import_run.source is null or start_import_run.source = '' then
    raise exception 'an import run needs a source' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if jsonb_typeof(coalesce(v_options -> 'scopeAliases', '[]'::jsonb)) <> 'array' then
    raise exception 'scopeAliases must be an array of { scope, of, entities }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    insert into "better_supabase"."import_runs" as r ("tenant_id", "source", "mapping", "dry_run", "full", "input_checksum", "correlation_id", "mapper_version", "scope_aliases", "plan", "lease_expires_at", "created_by")
    values (
      start_import_run.tenant,
      start_import_run.source,
      coalesce(v_options -> 'mapping', '{}'::jsonb),
      coalesce((v_options ->> 'dryRun')::boolean, false),
      coalesce((v_options ->> 'full')::boolean, false),
      v_options ->> 'inputChecksum',
      v_options ->> 'correlationId',
      nullif(v_options ->> 'mapperVersion', ''),
      coalesce(v_options -> 'scopeAliases', '[]'::jsonb),
      v_options -> 'plan',
      now() + interval '30 seconds',
      auth.uid()
    )
    returning r."id" into v_id;
  exception when unique_violation then
    raise exception 'an import of this source is already pending or running' using errcode = '55P03', hint = 'IMPORT_RUN_ACTIVE';
  end;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) to authenticated, service_role;

-- The first release's entry point: a run without options.
create or replace function "better_supabase"."start_import"(tenant uuid, source text, mapping jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select "better_supabase"."start_import_run"(start_import.tenant, start_import.source, jsonb_build_object('mapping', coalesce(start_import.mapping, '{}'::jsonb)));
$$;
revoke execute on function "better_supabase"."start_import"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import"(uuid, text, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."get_import_run"(id uuid, include_details boolean default true)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = get_import_run.id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to read this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if coalesce(get_import_run.include_details, true) then
    return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', v_run."errors", 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
  end if;
  return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', '[]'::jsonb, 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', 0
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_import_run"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."get_import_run"(uuid, boolean) to authenticated, service_role;

-- Newest first. filters is { source, status (each a value or a list), sort,
-- direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749).
create or replace function "better_supabase"."list_import_runs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_import_runs.filters, '{}'::jsonb);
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
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('source', 'status') then
      raise exception 'facet is one of source, status' using errcode = '22023', hint = 'IMPORT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'source' then (r."source")::text when 'status' then (r."status")::text end) as v
      from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
      select 1 from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."import_runs" r
      where r."tenant_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
revoke execute on function "better_supabase"."list_import_runs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_import_runs"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."cancel_import_run"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = cancel_import_run.id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."tenant_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."tenant_id", 'imports.manage'), false)) then
    raise exception 'not allowed to cancel this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'this import already finished' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "status" = better_supabase.as_column_type('canceled', (null::"better_supabase"."import_runs")."status"), "finished_at" = now()
  where r."id" = cancel_import_run.id;

  if v_run."dry_run" then
    delete from "better_supabase"."import_chunks" x where x."run_id" = cancel_import_run.id;
    delete from "better_supabase".import_run_issues i where i."run_id" = cancel_import_run.id;
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = cancel_import_run.id;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."cancel_import_run"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_import_run"(uuid) to authenticated, service_role;

-- The run moves from pending to running before the first batch, so a run
-- that dies mid-way is visible as running rather than pending.
create or replace function "better_supabase"."mark_import_running"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_runs" set "status" = 'running', "started_at" = now()
  where "id" = mark_import_running.id and "status" = 'pending';
  if not found then
    raise exception 'no pending import with this id' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."mark_import_running"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_import_running"(uuid) to service_role;

-- Closes a run whose rows the caller wrote itself (`defineImport` without a
-- target); `finish_import_run` closes a run that used `import_upsert_batch`.
create or replace function "better_supabase"."finish_import"(id uuid, status text, count integer, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_source text;
begin
  update "better_supabase"."import_runs" set "status" = better_supabase.as_column_type(finish_import.status, (null::"better_supabase"."import_runs")."status"),
    "finished_at" = now(),
    "counts" = case when finish_import.status = 'completed' then jsonb_build_object("source", jsonb_build_object('inserted', finish_import.count, 'updated', 0, 'unchanged', 0, 'conflicted', 0, 'missing', 0)) else "counts" end,
    "errors" = case when finish_import.error is null then "errors" else "errors" || jsonb_build_array(jsonb_build_object('entity', "source", 'key', null, 'code', 'IMPORT_ITEM_INVALID', 'message', finish_import.error)) end
  where "id" = finish_import.id
  returning "tenant_id", "source" into v_tenant, v_source;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if finish_import.status = 'failed' then
    null;
  else
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."finish_import"(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import"(uuid, text, integer, text) to service_role;

create or replace function "better_supabase"."import_note_issue"(run uuid, entity text, key text, kind text, code text, message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_note_issue.run;
  if v_tenant is null or import_note_issue.key is null or import_note_issue.key = '' then
    return;
  end if;
  insert into "better_supabase".import_run_issues ("run_id", "tenant_id", "source", "entity", "key", "kind", "code", "message")
  values (import_note_issue.run, v_tenant, v_source, import_note_issue.entity, import_note_issue.key, import_note_issue.kind, import_note_issue.code, import_note_issue.message);
end;
$$;

create or replace function "better_supabase"."import_note_warnings"(run uuid, entity text, warnings jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_warning jsonb;
begin
  if jsonb_typeof(import_note_warnings.warnings) is distinct from 'array' then
    return;
  end if;
  for v_warning in select value from jsonb_array_elements(import_note_warnings.warnings) loop
    perform "better_supabase"."import_note_issue"(
      import_note_warnings.run,
      import_note_warnings.entity,
      coalesce(v_warning ->> 'key', ''),
      'warning',
      coalesce(v_warning ->> 'code', 'IMPORT_WARNING'),
      coalesce(v_warning ->> 'message', '')
    );
  end loop;
end;
$$;
revoke execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) from public, anon, authenticated;
-- process_import_dry_run (security invoker, service role) re-records a dry
-- run's issues after its rollback.
grant execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) to service_role;
grant execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) to service_role;

create or replace function "better_supabase"."import_clear_issues"(run uuid, entity text, key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."tenant_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_clear_issues.run;
  if v_tenant is null then
    return;
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = v_tenant and i."source" = v_source
    and i."entity" = import_clear_issues.entity and i."key" = import_clear_issues.key
    and i."resolved_at" is null;
end;
$$;
revoke execute on function "better_supabase"."import_clear_issues"(uuid, text, text) from public, anon, authenticated;

-- Pages the issues of one run by keyset on (created_at, id): pass the previous page's next_cursor as
-- after; there is no offset (ADR 1357). The total counts at most 10,000 rows and is null on a
-- keyset page, so a caller keeps the one it read on the first page.

create or replace function "better_supabase"."list_import_issues"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_issues.row_limit, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_total integer;
  v_rows jsonb;
  v_next text;
  v_found integer;
begin
  select r."tenant_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_issues.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import issues' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_issues.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  else
    select count(*) into v_total from (
      select 1 from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
      limit 10001
    ) c;
  end if;
  select coalesce(jsonb_agg(to_jsonb(t) - 'id' - 'n' order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."kind", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object(
    'rows', v_rows,
    'total', case when v_total is null then null else least(v_total, 10000) end,
    'capped', coalesce(v_total > 10000, false),
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) to authenticated, service_role;

-- Every conflict of one run, paged by keyset on (created_at, id), where a batch's
-- conflictKeys stops at 100. Pass the previous page's next_cursor as after.
create or replace function "better_supabase"."list_import_conflicts"(run uuid, entity text default null, after text default null, row_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_conflicts.row_limit, 100), 1), 1000);
  v_after_at timestamptz;
  v_after_id uuid;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_conflicts.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import conflicts' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_conflicts.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('entity', t."entity", 'key', t."key", 'code', t."code", 'message', t."message", 'createdAt', t."created_at", 'resolvedAt', t."resolved_at") order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_conflicts.run and i."kind" = 'conflict'
        and (list_import_conflicts.entity is null or i."entity" = list_import_conflicts.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object('rows', v_rows, 'next_cursor', case when v_found > v_limit then v_next else null end);
end;
$$;
revoke execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) to authenticated, service_role;

-- Counts and the changed fields of a dry run, paged by position in the diff: pass the previous
-- page's next_cursor as after; there is no offset (ADR 1357).

create or replace function "better_supabase"."list_import_diff"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_counts jsonb;
  v_diff jsonb;
  v_limit integer := least(greatest(coalesce(list_import_diff.row_limit, 50), 1), 200);
  v_after integer := 0;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."tenant_id", r."counts", r."diff" into v_tenant, v_counts, v_diff from "better_supabase"."import_runs" r where r."id" = list_import_diff.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list the import diff' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_diff.after is not null then
    if list_import_diff.after !~ '^[0-9]{1,9}$' then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_after := list_import_diff.after::integer;
  end if;
  select coalesce(jsonb_agg(d.value order by d.ord) filter (where d.n <= v_limit), '[]'::jsonb),
    count(*),
    max(d.ord::text) filter (where d.n = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.value, p.ord, row_number() over (order by p.ord) as n
    from (
      select e.value, e.ord
      from jsonb_array_elements(coalesce(v_diff, '[]'::jsonb)) with ordinality e(value, ord)
      where e.ord > v_after
        and (list_import_diff.entity is null or e.value ->> 'entity' = list_import_diff.entity)
      order by e.ord
      limit v_limit + 1
    ) p
  ) d;
  return jsonb_build_object(
    'counts', case when list_import_diff.entity is null then v_counts else coalesce(v_counts -> list_import_diff.entity, '{}'::jsonb) end,
    'rows', v_rows,
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) to authenticated, service_role;

create or replace function "better_supabase"."resolve_import_conflict"(tenant uuid, source text, entity text, key text, action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_import_conflict.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to resolve an import conflict' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if resolve_import_conflict.action = 'keep' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = now()
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  elsif resolve_import_conflict.action = 'overwrite' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = null, "owned_hash" = null
    where x."tenant_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  else
    raise exception 'action must be keep or overwrite' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."tenant_id" = resolve_import_conflict.tenant
    and i."source" = resolve_import_conflict.source
    and i."entity" = resolve_import_conflict.entity
    and i."key" = resolve_import_conflict.key
    and i."kind" = 'conflict'
    and i."resolved_at" is null;
  get diagnostics v_resolved = row_count;
  return jsonb_build_object('action', resolve_import_conflict.action, 'resolved', v_resolved);
end;
$$;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to service_role;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."import_integrity"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_checks jsonb := '[]'::jsonb;
  v_name text;
  v_severity text;
  v_count integer;
  v_ids jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', import_integrity.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to check this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  for v_name, v_severity, v_count, v_ids in
    select 'duplicate_keys', 'error', count(*)::integer, coalesce(jsonb_agg(sample), '[]'::jsonb) from (
      select min(d."id"::text) as sample from "better_supabase"."import_records" d
      where d."tenant_id" = import_integrity.tenant
        and (import_integrity.source is null or d."source" = import_integrity.source)
      group by d."entity", d."external_key"
      having count(distinct d."subject_id") > 1
    ) q
  loop
    v_checks := v_checks || jsonb_build_array(jsonb_build_object(
      'name', v_name, 'severity', v_severity, 'count', v_count, 'ids', coalesce(v_ids, '[]'::jsonb)));
  end loop;
  return jsonb_build_object('checks', v_checks);
end;
$$;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to service_role;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to authenticated, service_role;

-- better_supabase.import_sources is the app's table: this block adds only the columns it needs.
alter table "better_supabase".import_sources add column if not exists "id" text;
alter table "better_supabase".import_sources add column if not exists "label_key" text;
alter table "better_supabase".import_sources add column if not exists "description_key" text;
alter table "better_supabase".import_sources add column if not exists "file_types" text[] not null default '{}';
alter table "better_supabase".import_sources add column if not exists "entities" text[] not null default '{}';
alter table "better_supabase".import_sources add column if not exists "docs_link" text;
create index if not exists "import_sources_id_idx" on "better_supabase".import_sources ("id");
alter table "better_supabase".import_sources enable row level security;
grant all on "better_supabase".import_sources to service_role;

create or replace function "better_supabase"."register_import_source"(id text, label_key text, description_key text, file_types text[], entities text[], docs_link text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'not allowed to register an import source' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  insert into "better_supabase".import_sources ("id", "label_key", "description_key", "file_types", "entities", "docs_link")
  values (register_import_source.id, register_import_source.label_key, register_import_source.description_key,
    coalesce(register_import_source.file_types, '{}'), coalesce(register_import_source.entities, '{}'), register_import_source.docs_link)
  on conflict ("id") do update set
    "label_key" = excluded."label_key",
    "description_key" = excluded."description_key",
    "file_types" = excluded."file_types",
    "entities" = excluded."entities",
    "docs_link" = excluded."docs_link";
end;
$$;
revoke execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) from public, anon, authenticated;
grant execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) to service_role;

create or replace function "better_supabase"."list_import_sources"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s."id", 'labelKey', s."label_key", 'descriptionKey', s."description_key",
    'fileTypes', s."file_types", 'entities', s."entities", 'docsLink', s."docs_link"
  ) order by s."id"), '[]'::jsonb)
  from "better_supabase".import_sources s
$$;
revoke execute on function "better_supabase"."list_import_sources"() from public, anon;
grant execute on function "better_supabase"."list_import_sources"() to authenticated, service_role;

-- Every run of the tenant, whoever started it: the CLI, an API or the UI.
-- Needs the permission that lists the tenant's runs.
create or replace function "better_supabase"."list_import_source_runs"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_source_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', r."id", 'source', r."source", 'status', r."status", 'createdAt', r."created_at"
    ) order by r."created_at" desc), '[]'::jsonb)
    from "better_supabase"."import_runs" r
    where r."tenant_id" = list_import_source_runs.tenant
      and (list_import_source_runs.source is null or r."source" = list_import_source_runs.source)
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_source_runs"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_import_source_runs"(uuid, text) to authenticated, service_role;


-- Writes the items of one entity: an unknown key inserts, an equal hash is
-- unchanged and writes nothing, a changed hash updates unless the row changed
-- after the last import (conflicted). Returns the counts and the item errors.
create or replace function "better_supabase"."import_apply_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_apply_batch.run;
  v_entity text := import_apply_batch.entity;
  v_items jsonb := import_apply_batch.items;
  v_run "better_supabase"."import_runs";
  v_item jsonb;
  v_call jsonb;
  v_key text;
  v_scope text;
  v_data jsonb;
  v_hash text;
  v_source_at timestamptz;
  v_diff jsonb := '[]'::jsonb;
  v_rec "better_supabase"."import_records";
  v_other text;
  v_found boolean;
  v_done boolean;
  v_subject_id text;
  v_subject_type text;
  v_current timestamptz;
  v_owned text;
  v_natural text;
  v_ref_map jsonb := '{}'::jsonb;
  v_resolved jsonb := '{}'::jsonb;
  v_out jsonb;
  v_subjects jsonb;
  v_subject jsonb;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
  v_conflicted integer := 0;
  v_conflict_keys jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_issue text;
  v_message text;
  v_hint text;
  v_isolate boolean := false;
  v_clear_keys text[] := '{}';
  v_known jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_slot text;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if v_entity <> all (array[]::text[]) then
    raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
  end if;
  if jsonb_typeof(v_items) <> 'array' then
    raise exception 'items must be an array of { key, scope, data, refs }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  v_ref_map := '{}'::jsonb;
  v_known := coalesce((
    select jsonb_object_agg(k."scope" || chr(31) || k."external_key", to_jsonb(k))
    from "better_supabase"."import_records" k
    where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
      and k."entity" = v_entity and k."role" = 'primary'
      and (k."scope", k."external_key") in (
        select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(v_items) e
      )
  ), '{}'::jsonb);

  -- Happy path runs the whole batch inside one subtransaction to avoid
  -- exceeding Postgres's 64-entry subtransaction cache; any failure rolls
  -- back and replays row-by-row with per-item isolation.
  loop
    v_diff := '[]'::jsonb;
    v_inserted := 0;
    v_updated := 0;
    v_unchanged := 0;
    v_conflicted := 0;
    v_conflict_keys := '[]'::jsonb;
    v_errors := '[]'::jsonb;
    v_warnings := '[]'::jsonb;
    v_clear_keys := '{}';
    v_seen := '{}'::jsonb;
    begin
      for v_item in
        select e.value from jsonb_array_elements(v_items) e
        order by e.value #>> '{data,orderBy}', e.value #>> '{data,readAt}', e.value ->> 'key'
      loop
        v_issue := null;
        v_key := v_item ->> 'key';
        v_scope := coalesce(v_item ->> 'scope', '');
        v_data := v_item -> 'data';

        if v_key is null or v_key = '' or jsonb_typeof(v_data) is distinct from 'object' then
          v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', 'IMPORT_ITEM_INVALID', 'message', 'an item needs a key and a data object'));
          perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', 'IMPORT_ITEM_INVALID', 'an item needs a key and a data object');
          continue;
        end if;

        

        if not v_isolate then
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
        else
          begin
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
          exception when others then
            get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
            v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
            perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), v_message);
          end;
        end if;
      end loop;

      

      if cardinality(v_clear_keys) > 0 then
        update "better_supabase".import_run_issues i
        set "resolved_at" = now()
        where i."tenant_id" = v_run."tenant_id"
          and i."source" = v_run."source"
          and i."entity" = v_entity
          and i."key" = any (v_clear_keys)
          and i."resolved_at" is null;
      end if;

      exit;
    exception when others then
      if v_isolate then
        raise;
      end if;
      v_isolate := true;
    end;
  end loop;

  perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_warnings);

  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'unchanged', v_unchanged, 'conflicted', v_conflicted, 'errors', v_errors) || case when jsonb_array_length(v_conflict_keys) > 0 then jsonb_build_object('conflictKeys', v_conflict_keys) else '{}'::jsonb end || case when jsonb_array_length(v_diff) > 0 then jsonb_build_object('diff', v_diff) else '{}'::jsonb end || case when jsonb_array_length(v_warnings) > 0 then jsonb_build_object('warnings', v_warnings) else '{}'::jsonb end;
end;
$$;
revoke execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) to service_role;

-- Turns import mode on for the rest of the transaction (ADR 0141): the outbox
-- applies the imports.events policy, the audit log tags entries as
-- integration with the correlation id import:<run> (imports.audit decides rows
-- or one summary per entity) and ctx.importing() guards skip their side
-- effects. The setting is transaction-local and better_supabase.import_run()
-- only reports it to the service role, so no user session can turn it on.
create or replace function "better_supabase"."begin_import_session"(run uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can begin an import session' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  select r."status"::text into v_status from "better_supabase"."import_runs" r where r."id" = begin_import_session.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_status <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  perform set_config('better_supabase.import_run', begin_import_session.run::text, true);
  perform set_config('better_supabase.correlation_id', 'import:' || begin_import_session.run::text, true);
  perform set_config('better_supabase.import_events', '{}', true);
  perform set_config('better_supabase.import_audit', 'rows', true);
  return begin_import_session.run;
end;
$$;
revoke execute on function "better_supabase"."begin_import_session"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."begin_import_session"(uuid) to service_role;

-- The single write path of an import (service role). It begins the import
-- session for its writes and restores the caller's settings afterwards. A dry
-- run writes inside a subtransaction it rolls back, then keeps the counts.
create or replace function "better_supabase"."import_upsert_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_upsert_batch.run;
  v_entity text := import_upsert_batch.entity;
  v_run "better_supabase"."import_runs";
  v_result jsonb;
  v_row jsonb;
  v_name text;
  v_previous jsonb := '{}'::jsonb;
  v_before jsonb;
  v_keys jsonb := '[]'::jsonb;
  -- process_import_dry_run holds every batch of a dry run in one transaction
  -- and records the keys, issues and counts itself after its rollback.
  v_hold boolean := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '') = import_upsert_batch.run::text;
begin
  -- No row lock here: two batches of one run write at the same time, and the
  -- counts update at the end is the only statement that locks the run row.
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  v_hold := v_hold and v_run."dry_run";
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? v_entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = v_run_id
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    raise exception 'an earlier import wave still has open chunks' using errcode = '55000', hint = 'IMPORT_DEPENDENCY_OPEN';
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    v_previous := v_previous || jsonb_build_object(v_name, coalesce(current_setting(v_name, true), ''));
  end loop;
  perform "better_supabase"."begin_import_session"(v_run_id);

  if v_hold then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
    v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
    v_result := v_result || jsonb_build_object('keys', v_keys);
  elsif v_run."dry_run" then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    begin
      v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
      v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."tenant_id" = v_run."tenant_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
      raise exception 'dry run' using errcode = 'BSDRY';
    exception when sqlstate 'BSDRY' then
      null;
    end;
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);
  else
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
  end if;
  if not v_hold then

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    perform set_config(v_name, v_previous ->> v_name, true);
  end loop;

  if not v_hold then
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
  end if;
  return v_result || jsonb_build_object('dryRun', v_run."dry_run");
end;
$$;
revoke execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) to service_role;

-- Bulk external key to subject. keys is an array of text, or of { key, scope,
-- role }; a scope that aliases another resolves through it.
create or replace function "better_supabase"."import_resolve"(run uuid, entity text, keys jsonb)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = import_resolve.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if jsonb_typeof(import_resolve.keys) <> 'array' then
    raise exception 'keys must be an array' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('key', q.key, 'scope', q.scope, 'role', q.role, 'subjectType', m."subject_type", 'subjectId', m."subject_id") order by q.ord)
    from (
      select k.ord,
        case when jsonb_typeof(k.value) = 'string' then k.value #>> '{}' else k.value ->> 'key' end as key,
        case when jsonb_typeof(k.value) = 'string' then '' else coalesce(k.value ->> 'scope', '') end as scope,
        case when jsonb_typeof(k.value) = 'string' then 'primary' else coalesce(k.value ->> 'role', 'primary') end as role
      from jsonb_array_elements(import_resolve.keys) with ordinality k(value, ord)
    ) q
    join lateral (
      select d."subject_type" as "subject_type", d."subject_id" as "subject_id", 0 as preference
      from "better_supabase"."import_dry_run_keys" d
      where v_run."dry_run" and d."run_id" = import_resolve.run and d."entity" = import_resolve.entity
        and d."external_key" = q.key and d."scope" = q.scope and q.role = 'primary'
        and d."action" <> 'error' and d."subject_id" is not null
      union all
      (select x."subject_type", x."subject_id", 1
      from "better_supabase"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source"
        and x."entity" = import_resolve.entity and x."external_key" = q.key and x."role" = q.role
        and (x."scope" = q.scope or x."scope" in (
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = q.scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? import_resolve.entity)
        ))
      order by (x."scope" = q.scope) desc
      limit 1)
      order by 3
      limit 1
    ) m on true
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) to service_role;

-- Closes a run that wrote through import_upsert_batch. A full run marks the
-- records of its entities it didn't see, and never deletes them.
create or replace function "better_supabase"."finish_import_run"(run uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := finish_import_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_missing integer;
  v_total integer := 0;
  v_counts jsonb;
  v_outcome text := 'completed';
  v_expected integer;
  v_applied integer;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if exists (select 1 from "better_supabase"."import_chunks" c where c."run_id" = v_run_id and c."status" <> 'done') then
    raise exception 'the import has chunks that are not done' using errcode = 'PT409', hint = 'IMPORT_CHUNKS_OPEN';
  end if;
  v_counts := v_run."counts";

  if v_run."full" then
    for v_entity in select k.key from jsonb_object_keys(v_run."counts") k(key) loop
      select count(*)::integer into v_missing from "better_supabase"."import_records" x
      where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
        and x."role" = 'primary' and x."last_run_id" <> v_run_id
        and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      if not v_run."dry_run" then
        update "better_supabase"."import_records" x set "went_missing_at" = coalesce(x."went_missing_at", now())
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."entity" = v_entity
          and x."last_run_id" <> v_run_id
          and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."tenant_id" = v_run."tenant_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      end if;
      v_counts := jsonb_set(v_counts, array[v_entity, 'missing'], to_jsonb(v_missing));
    end loop;
  end if;

  if v_run."plan" is not null and jsonb_typeof(v_run."plan") = 'object' then
    -- The plan's entity counts; waves and unordered are its other keys.
    for v_entity in select k.key from jsonb_each(v_run."plan") k where jsonb_typeof(k.value) = 'number' loop
      v_expected := coalesce((v_run."plan" ->> v_entity)::integer, 0);
      v_applied := coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'unchanged')::integer, 0);
      if v_applied < v_expected then
        v_outcome := 'incomplete';
        v_counts := jsonb_set(coalesce(v_counts, '{}'::jsonb), array[v_entity, 'missing'], to_jsonb(v_expected - v_applied), true);
      end if;
    end loop;
  end if;
  if v_outcome = 'completed' and (
    jsonb_array_length(coalesce(v_run."errors", '[]'::jsonb)) > 0
    or exists (
      select 1 from jsonb_each(coalesce(v_counts, '{}'::jsonb)) v_entity_counts(key, value)
      where coalesce((v_entity_counts.value ->> 'conflicted')::integer, 0) > 0
    )
  ) then
    v_outcome := 'completed_with_issues';
  end if;

  update "better_supabase"."import_runs" r set "status" = better_supabase.as_column_type('completed', (null::"better_supabase"."import_runs")."status"), "outcome" = v_outcome, "finished_at" = now(), "counts" = v_counts
  where r."id" = v_run_id;

  if not v_run."dry_run" then
    for v_entity in select k.key from jsonb_object_keys(v_counts) k(key) loop
      v_total := v_total + coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0) + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0);
      null;
    end loop;
    null;
  else
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = v_run_id;
  end if;
  return v_counts;
end;
$$;
revoke execute on function "better_supabase"."finish_import_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import_run"(uuid) to service_role;

create or replace function "better_supabase"."heartbeat_import_run"(run uuid, seconds integer default 30)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_until timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can heartbeat an import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_runs" r set "heartbeat_at" = now(), "lease_expires_at" = now() + make_interval(secs => greatest(heartbeat_import_run.seconds, 1))
  where r."id" = heartbeat_import_run.run and r."status" = 'running'
  returning r."lease_expires_at" into v_until;
  if v_until is null then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  return v_until;
end;
$$;
revoke execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) to service_role;

create or replace function "better_supabase"."import_ensure_ref"(tenant uuid, kind text, key text, defaults jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_created boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can ensure an import ref' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if import_ensure_ref.kind is null or import_ensure_ref.key is null or import_ensure_ref.key = '' then
    raise exception 'a ref needs a kind and a key' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select r."id" into v_id from "better_supabase".import_refs r
  where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
  if v_id is null then
    insert into "better_supabase".import_refs ("tenant_id", "kind", "key", "payload")
    values (import_ensure_ref.tenant, import_ensure_ref.kind, import_ensure_ref.key, coalesce(import_ensure_ref.defaults, '{}'::jsonb))
    on conflict ("tenant_id", "kind", "key") do nothing
    returning "id" into v_id;
    v_created := v_id is not null;
    if v_id is null then
      select r."id" into v_id from "better_supabase".import_refs r
      where r."tenant_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
    end if;
  end if;
  return jsonb_build_object(
    'id', v_id,
    'created', v_created,
    'warnings', case when v_created then jsonb_build_array(jsonb_build_object('code', 'IMPORT_REF_CREATED', 'kind', import_ensure_ref.kind, 'key', import_ensure_ref.key)) else '[]'::jsonb end
  );
end;
$$;
revoke execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) to service_role;

create or replace function "better_supabase"."import_entities"()
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select array[]::text[] $$;
revoke execute on function "better_supabase"."import_entities"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_entities"() to service_role;


create or replace function "better_supabase"."rebase_import_records"(tenant uuid, source text, entities text[] default null, keys text[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can rebase import records' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_records" x
  set "subject_imported_updated_at" = coalesce((null), x."subject_imported_updated_at"),
      "owned_hash" = coalesce((null), x."owned_hash")
  where x."tenant_id" = rebase_import_records.tenant
    and x."source" = rebase_import_records.source
    and (rebase_import_records.entities is null or x."entity" = any (rebase_import_records.entities))
    and (rebase_import_records.keys is null or x."external_key" = any (rebase_import_records.keys));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) to service_role;


-- Queues one job per chunk of an entity's items, so a worker writes a large
-- import in batches; the dedupe key makes a retry harmless.
create or replace function "better_supabase"."enqueue_import_chunks"(run uuid, entity text, chunks integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_chunk integer;
  v_failed integer[];
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = enqueue_import_chunks.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if enqueue_import_chunks.chunks is null or enqueue_import_chunks.chunks < 1 then
    raise exception 'chunks must be at least 1' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select coalesce(array_agg(x."chunk"), '{}') into v_failed from "better_supabase"."import_chunks" x
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed';
  -- A failed chunk that still has its items goes back to pending, with a new
  -- job, so a retry reaches it.
  update "better_supabase"."import_chunks" x set "status" = 'pending', "claimed_at" = null,
    "done_at" = null, "result" = null
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed' and x."items" is not null;
  for v_chunk in 0 .. enqueue_import_chunks.chunks - 1 loop
    if v_chunk = any (v_failed) then
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text || ':retry:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    else
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text, dedupe_running => false);
    end if;
  end loop;
  return enqueue_import_chunks.chunks;
end;
$$;
revoke execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) to service_role;

-- Stores the items of one chunk of an entity, ready for a worker. Storing a chunk
-- again before it is done replaces its items; a done chunk is left as it is and
-- the answer is false.
create or replace function "better_supabase"."store_import_chunk"(run uuid, entity text, chunk integer, items jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = store_import_chunk.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."staging_closed_at" is not null then
    raise exception 'the import''s staging is closed; no more chunks are taken' using errcode = 'PT409', hint = 'IMPORT_STAGING_CLOSED';
  end if;
  if store_import_chunk.chunk is null or store_import_chunk.chunk < 0 or jsonb_typeof(store_import_chunk.items) is distinct from 'array' then
    raise exception 'a chunk has a number from 0 and an array of items' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  insert into "better_supabase"."import_chunks" ("run_id", "tenant_id", "entity", "chunk", "items")
  values (store_import_chunk.run, v_run."tenant_id", store_import_chunk.entity, store_import_chunk.chunk, store_import_chunk.items)
  on conflict ("run_id", "entity", "chunk") do update
    set "items" = excluded."items", "status" = 'pending', "claimed_at" = null, "result" = null, "done_at" = null
    where "better_supabase"."import_chunks"."status" <> 'done';
  return found;
end;
$$;
revoke execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- Marks a chunk failed with the message a worker gives, so a run can report it
-- instead of retrying it forever. Storing the chunk again makes it pending. A done
-- chunk stays done and the answer is false. A final failure (the queue's last
-- attempt) also fails the run with the chunk's message.

create or replace function "better_supabase"."fail_import_chunk"(run uuid, entity text, chunk integer, message text, final boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_message text := left(coalesce(fail_import_chunk.message, ''), 500);
begin
  update "better_supabase"."import_chunks" x set "status" = 'failed', "done_at" = now(),
    "result" = jsonb_build_object('failed', true, 'message', v_message)
  where x."run_id" = fail_import_chunk.run and x."entity" = fail_import_chunk.entity
    and x."chunk" = fail_import_chunk.chunk and x."status" in ('pending', 'claimed', 'failed');
  if not found then
    return false;
  end if;
  if coalesce(fail_import_chunk.final, false) then
    update "better_supabase"."import_runs" r set "status" = better_supabase.as_column_type('failed', (null::"better_supabase"."import_runs")."status"), "outcome" = 'failed', "finished_at" = now(),
      "errors" = r."errors" || jsonb_build_array(jsonb_build_object(
        'entity', fail_import_chunk.entity, 'key', null, 'code', 'IMPORT_CHUNK_FAILED',
        'message', 'chunk ' || fail_import_chunk.chunk::text || ': ' || v_message))
    where r."id" = fail_import_chunk.run and r."status" in ('pending', 'running');
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) to service_role;

-- Takes a pending chunk, or one whose claim is older than lease seconds (a worker
-- that died), and returns { entity, chunk, items }. Null when the chunk is done,
-- missing or held by a live worker. Rows another worker holds are skipped, not waited for.
create or replace function "better_supabase"."claim_import_chunk"(run uuid, entity text, chunk integer, lease integer default 300)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_items jsonb;
begin
  with pick as (
    select x."run_id", x."entity", x."chunk"
    from "better_supabase"."import_chunks" x
    where x."run_id" = claim_import_chunk.run and x."entity" = claim_import_chunk.entity and x."chunk" = claim_import_chunk.chunk
      and x."items" is not null
      and (x."status" = 'pending' or (x."status" = 'claimed' and x."claimed_at" < now() - make_interval(secs => greatest(claim_import_chunk.lease, 1))))
    for update skip locked
  )
  update "better_supabase"."import_chunks" x set "status" = 'claimed', "claimed_at" = now()
  from pick
  where x."run_id" = pick."run_id" and x."entity" = pick."entity" and x."chunk" = pick."chunk"
  returning x."items" into v_items;
  if v_items is null then
    return null;
  end if;
  return jsonb_build_object('entity', claim_import_chunk.entity, 'chunk', claim_import_chunk.chunk, 'items', v_items);
end;
$$;
revoke execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) to service_role;

-- Marks a claimed chunk done and keeps what its batch answered. Its items are
-- written, so they are dropped.
create or replace function "better_supabase"."complete_import_chunk"(run uuid, entity text, chunk integer, result jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = complete_import_chunk.result, "items" = null
  where x."run_id" = complete_import_chunk.run and x."entity" = complete_import_chunk.entity
    and x."chunk" = complete_import_chunk.chunk and x."status" = 'claimed';
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- One worker step: claim the chunk, write it with import_upsert_batch and mark it
-- done, in one transaction, so a failure leaves the chunk pending for the next try.
-- A chunk that is done answers what its batch answered; one that is missing or
-- held by another worker, or of a run that is not running, answers { skipped: true };
-- one marked failed answers { failed: true, message }. A chunk whose earlier wave
-- is still open is queued again with a delay and answers { waiting: true }.
create or replace function "better_supabase"."process_import_chunk"(run uuid, entity text, chunk integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_done jsonb;
  v_claim jsonb;
  v_result jsonb;
begin
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'done';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('done', true);
  end if;
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'failed';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('failed', true);
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = process_import_chunk.run;
  if not found or v_run."status" <> 'running' then
    return jsonb_build_object('skipped', true);
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? process_import_chunk.entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = process_import_chunk.run
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', process_import_chunk.run, 'entity', process_import_chunk.entity, 'chunk', process_import_chunk.chunk), delay => 10, dedupe_key => process_import_chunk.run::text || ':' || process_import_chunk.entity || ':' || process_import_chunk.chunk::text || ':wait:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    return jsonb_build_object('waiting', true);
  end if;
  v_claim := "better_supabase"."claim_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk);
  if v_claim is null then
    return jsonb_build_object('skipped', true);
  end if;
  v_result := "better_supabase"."import_upsert_batch"(process_import_chunk.run, process_import_chunk.entity, v_claim -> 'items');
  perform "better_supabase"."complete_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk, v_result);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) to service_role;

-- How many chunks of a run are pending, claimed and done, so a caller knows when to
-- finish the run.
create or replace function "better_supabase"."import_chunk_progress"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'pending', count(*) filter (where x."status" = 'pending'),
    'claimed', count(*) filter (where x."status" = 'claimed'),
    'done', count(*) filter (where x."status" = 'done'),
    'failed', count(*) filter (where x."status" = 'failed'),
    'stagingClosed', exists (
      select 1 from "better_supabase"."import_runs" r
      where r."id" = import_chunk_progress.run and r."staging_closed_at" is not null)
  )
  from "better_supabase"."import_chunks" x
  where x."run_id" = import_chunk_progress.run
$$;
revoke execute on function "better_supabase"."import_chunk_progress"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_progress"(uuid) to service_role;

-- Marks that every chunk of a run is stored: store_import_chunk refuses new
-- ones with IMPORT_STAGING_CLOSED, and with chunks.requireClosedStaging
-- finish_import_run waits for it. Closing again keeps the first time; a run
-- that is not pending or running answers IMPORT_RUN_NOT_RUNNING.
create or replace function "better_supabase"."close_import_staging"(run uuid)
returns timestamptz
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = close_import_staging.run for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "staging_closed_at" = coalesce(r."staging_closed_at", now())
  where r."id" = close_import_staging.run
  returning r."staging_closed_at" into v_run."staging_closed_at";
  return v_run."staging_closed_at";
end;
$$;
revoke execute on function "better_supabase"."close_import_staging"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."close_import_staging"(uuid) to service_role;

-- Writes every pending chunk of a dry run in one transaction and rolls it back
-- at the end, so a later entity resolves the rows an earlier one would create
-- (ADR 1294). Store all chunks first; the call is as long as the whole import.
-- It locks the run and its chunks for the whole call, so a second call waits
-- and a queue worker's process_import_chunk skips them; don't also enqueue the
-- chunks of a dry run.
create or replace function "better_supabase"."process_import_dry_run"(run uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := process_import_dry_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_chunk record;
  v_result jsonb;
  v_keys jsonb;
  v_row jsonb;
  v_entry jsonb;
  v_found jsonb := '[]'::jsonb;
  v_message text;
  v_hint text;
  v_processed integer := 0;
  v_failed integer := 0;
  v_previous text := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '');
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not v_run."dry_run" then
    raise exception 'only a dry run writes its chunks in one rolled-back transaction' using errcode = '22023', hint = 'IMPORT_NOT_DRY_RUN';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;

  -- A chunk a worker claimed within the default lease is still being written
  -- in another transaction, so its rows would be missing here.
  if exists (
    select 1 from "better_supabase"."import_chunks" x
    where x."run_id" = v_run_id and x."status" = 'claimed'
      and x."claimed_at" >= now() - interval '300 seconds'
  ) then
    raise exception 'a worker holds a chunk of this dry run; process a dry run with process_import_dry_run only' using errcode = 'PT409', hint = 'IMPORT_DRY_RUN_BUSY';
  end if;
  -- Locked outside the rolled-back block, so the locks outlive its rollback.
  perform 1 from "better_supabase"."import_chunks" x
  where x."run_id" = v_run_id and x."status" in ('pending', 'claimed') and x."items" is not null
  for update;

  perform set_config('better_supabase.import_dry_run_hold', v_run_id::text, true);
  begin
    for v_chunk in
      select x."entity" as entity, x."chunk" as chunk
      from "better_supabase"."import_chunks" x
      left join lateral (
        select w.n from jsonb_array_elements(case when jsonb_typeof(v_run."plan" -> 'waves') = 'array' then v_run."plan" -> 'waves' else '[]'::jsonb end) with ordinality as w(wave, n)
        where w.wave ? x."entity"
        limit 1
      ) wave on true
      left join lateral (
        select min(o."created_at") as first_at from "better_supabase"."import_chunks" o
        where o."run_id" = v_run_id and o."entity" = x."entity"
      ) staged on true
      where x."run_id" = v_run_id and x."status" = 'pending' and x."items" is not null
      order by wave.n nulls last, staged.first_at, x."entity", x."chunk"
    loop
      begin
        v_result := "better_supabase"."process_import_chunk"(v_run_id, v_chunk.entity, v_chunk.chunk);
        v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'result', v_result));
      exception when others then
        get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
        -- A chunk whose earlier wave failed stays pending.
        if v_hint is distinct from 'IMPORT_DEPENDENCY_OPEN' then
          v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'failed', true, 'message', v_message));
        end if;
      end;
    end loop;
    raise exception 'dry run' using errcode = 'BSDRY';
  exception when sqlstate 'BSDRY' then
    null;
  end;
  perform set_config('better_supabase.import_dry_run_hold', v_previous, true);

  for v_entry in select e.value from jsonb_array_elements(v_found) e loop
    v_entity := v_entry ->> 'entity';
    if coalesce((v_entry ->> 'failed')::boolean, false) then
      perform "better_supabase"."fail_import_chunk"(v_run_id, v_entity, (v_entry ->> 'chunk')::integer, v_entry ->> 'message');
      v_failed := v_failed + 1;
      continue;
    end if;
    v_result := v_entry -> 'result';
    if coalesce((v_result ->> 'skipped')::boolean, false) then
      continue;
    end if;
    v_keys := coalesce(v_result -> 'keys', '[]'::jsonb);
    v_result := v_result - 'keys';
    update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = v_result, "items" = null, "claimed_at" = null
    where x."run_id" = v_run_id and x."entity" = v_entity and x."chunk" = (v_entry ->> 'chunk')::integer
      and x."status" in ('pending', 'claimed');
    if not found then
      continue;
    end if;
    
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "tenant_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."tenant_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
    v_processed := v_processed + 1;
  end loop;

  return jsonb_build_object('processed', v_processed, 'failed', v_failed,
    'counts', (select r."counts" from "better_supabase"."import_runs" r where r."id" = v_run_id));
end;
$$;
revoke execute on function "better_supabase"."process_import_dry_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_dry_run"(uuid) to service_role;

-- The imports job of maintenance(): drops the items of chunks whose run ended
-- and of failed chunks older than keepFailedItems.
create or replace function "better_supabase"."import_chunk_maintenance"()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_canceled integer := 0;
  v_failed integer := 0;
  v_cleared integer;
  v_stale "better_supabase"."import_runs";
begin
  update "better_supabase"."import_chunks" x set "items" = null
  where x."items" is not null
    and (x."run_id" in (
        select r."id" from "better_supabase"."import_runs" r
        where r."status" in ('completed', 'canceled')
          or (r."status" = 'failed' and r."finished_at" < now() - interval '7 days'))
      or (x."status" = 'failed' and x."done_at" < now() - interval '7 days'));
  get diagnostics v_cleared = row_count;
  return jsonb_build_object('cleared', v_cleared, 'canceled', v_canceled, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."import_chunk_maintenance"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_maintenance"() to service_role;

-- Clears the content hash of the records of a source (and entity) that a run of
-- another mapper version last wrote, so the next import treats them as changed and
-- rewrites them through their target (a row a user changed since stays as it is, as
-- for any changed hash). Returns how many records it cleared.
create or replace function "better_supabase"."reapply_import_records"(tenant uuid, source text, mapper_version text, entity text default null)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  update "better_supabase"."import_records" x set "content_hash" = ''
  where x."tenant_id" = reapply_import_records.tenant and x."source" = reapply_import_records.source
    and (reapply_import_records.entity is null or x."entity" = reapply_import_records.entity)
    and x."content_hash" <> ''
    and (select r."mapper_version" from "better_supabase"."import_runs" r where r."id" = x."last_run_id") is distinct from reapply_import_records.mapper_version;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) to service_role;

-- The record map of a source as { entity, scope, key, role, hash, subjectType,
-- subjectId }, one object per record in key order, so a caller can compare what the
-- source sends with what was imported without reading the rows.
create or replace function "better_supabase"."export_import_hashes"(tenant uuid, source text, entity text default null)
returns setof jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('entity', x."entity", 'scope', x."scope", 'key', x."external_key", 'role', x."role",
    'hash', x."content_hash", 'subjectType', x."subject_type", 'subjectId', x."subject_id")
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes.tenant and x."source" = export_import_hashes.source
    and (export_import_hashes.entity is null or x."entity" = export_import_hashes.entity)
  order by x."entity", x."scope", x."external_key", x."role"
$$;
revoke execute on function "better_supabase"."export_import_hashes"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes"(uuid, text, text) to service_role;

-- Keyset-paginated record map of a source as typed columns, avoiding jsonb
-- construction and unbounded scans on large imports.
create or replace function "better_supabase"."export_import_hashes_page"(
  p_tenant_id uuid,
  p_source text,
  p_entity text default null,
  p_role text default null,
  p_after_entity text default null,
  p_after_scope text default null,
  p_after_key text default null,
  p_limit integer default 1000
)
returns table (
  entity text,
  scope text,
  external_key text,
  role text,
  content_hash text,
  subject_type text,
  subject_id text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    x."entity" as entity,
    x."scope" as scope,
    x."external_key" as external_key,
    x."role" as role,
    x."content_hash" as content_hash,
    x."subject_type" as subject_type,
    x."subject_id" as subject_id
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes_page.p_tenant_id
    and x."source" = export_import_hashes_page.p_source
    and (export_import_hashes_page.p_entity is null or x."entity" = export_import_hashes_page.p_entity)
    and (export_import_hashes_page.p_role is null or x."role" = export_import_hashes_page.p_role)
    and (
      export_import_hashes_page.p_after_entity is null
      or (x."entity", x."scope", x."external_key") > (
        export_import_hashes_page.p_after_entity,
        coalesce(export_import_hashes_page.p_after_scope, ''),
        coalesce(export_import_hashes_page.p_after_key, '')
      )
    )
  order by x."entity", x."scope", x."external_key", x."role"
  limit least(greatest(coalesce(export_import_hashes_page.p_limit, 1000), 1), 10000)
$$;
revoke execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."import_runs" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_runs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_runs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_runs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."import_records" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_records" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_records" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_records" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block-data imports
-- @bsb-hash sha256:b3b70731ac2580c40b791bbb3edbc34cb118577647dc2108cf4866a587c981b2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('imports', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block imports@4 managed
-- @bsb-hash sha256:2e2743f4a17f74bdf4042f1f35a70d2ccfdcad903d57f7abafe72aeaeb229017
-- Import runs and the external record map. import_upsert_batch writes items through the targets blocks and the app register, skips equal content, reports rows a user changed since the last import and marks missing keys on full runs. The dry run, parsing and mapping live in TypeScript.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."import_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "source" text not null,
  "status" text not null default 'pending',
  "mapping" jsonb not null default '{}'::jsonb,
  "counts" jsonb not null default '{}'::jsonb,
  "errors" jsonb not null default '[]'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."import_runs" add column "dry_run" boolean not null default false;
alter table "better_supabase"."import_runs" add column "diff" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column "full" boolean not null default false;
alter table "better_supabase"."import_runs" add column "input_checksum" text;
alter table "better_supabase"."import_runs" add column "correlation_id" text;
alter table "better_supabase"."import_runs" add column "mapper_version" text;
alter table "better_supabase"."import_runs" add column "scope_aliases" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."import_runs" add column "started_at" timestamptz;
alter table "better_supabase"."import_runs" add column "finished_at" timestamptz;
alter table "better_supabase"."import_runs" add column "plan" jsonb;
alter table "better_supabase"."import_runs" add column "outcome" text;
alter table "better_supabase"."import_runs" add column "lease_expires_at" timestamptz;
alter table "better_supabase"."import_runs" add column "heartbeat_at" timestamptz;
alter table "better_supabase"."import_runs" add column "staging_closed_at" timestamptz;
alter table "better_supabase"."import_runs" add constraint "bsb_import_runs_status"
  check ("status" in ('pending', 'running', 'completed', 'failed', 'canceled'));
alter table "better_supabase"."import_runs" enable row level security;
revoke all on "better_supabase"."import_runs" from public, anon, authenticated;
grant select on "better_supabase"."import_runs" to authenticated;
grant all on "better_supabase"."import_runs" to service_role;
create index "import_runs_tenant_idx" on "better_supabase"."import_runs" ("org_id");
-- One pending or running run per organization and source.
create unique index "import_runs_active_idx" on "better_supabase"."import_runs" ("org_id", "source") where "status" in ('pending', 'running');

create table "better_supabase"."import_records" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "source" text not null,
  "scope" text not null default '',
  "entity" text not null,
  "external_key" text not null,
  "role" text not null default 'primary',
  "subject_type" text not null,
  "subject_id" text not null,
  "content_hash" text not null,
  "first_run_id" uuid not null,
  "last_run_id" uuid not null,
  "subject_imported_updated_at" timestamptz,
  "source_updated_at" timestamptz,
  "owned_hash" text,
  "went_missing_at" timestamptz,
  constraint "import_records_key" unique ("org_id", "source", "scope", "entity", "external_key", "role")
);
create index "import_records_subject_idx" on "better_supabase"."import_records" ("org_id", "subject_type", "subject_id");
create index "import_records_export_hashes_idx" on "better_supabase"."import_records" ("org_id", "source", "role", "entity", "scope", "external_key");
alter table "better_supabase"."import_records" enable row level security;
revoke all on "better_supabase"."import_records" from public, anon, authenticated;
grant select on "better_supabase"."import_records" to authenticated;
grant all on "better_supabase"."import_records" to service_role;
create table "better_supabase".import_refs (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "kind" text not null,
  "key" text not null,
  "payload" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  constraint import_refs_key unique ("org_id", "kind", "key")
);
alter table "better_supabase".import_refs enable row level security;
revoke all on "better_supabase".import_refs from public, anon, authenticated;
grant all on "better_supabase".import_refs to service_role;

create table "better_supabase"."import_chunks" (
  "run_id" uuid not null references "better_supabase"."import_runs" ("id") on delete cascade,
  "org_id" uuid not null,
  "entity" text not null,
  "chunk" integer not null,
  "items" jsonb,
  "status" text not null default 'pending',
  "result" jsonb,
  "claimed_at" timestamptz,
  "done_at" timestamptz,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "chunk")
);
-- A done chunk keeps its result and drops its items (ADR 1223).
alter table "better_supabase"."import_chunks" alter column "items" drop not null;
alter table "better_supabase"."import_chunks" add constraint "bsb_import_chunks_status"
  check ("status" in ('pending', 'claimed', 'done', 'failed'));
alter table "better_supabase"."import_chunks" enable row level security;
revoke all on "better_supabase"."import_chunks" from public, anon, authenticated;
grant all on "better_supabase"."import_chunks" to service_role;
create index "import_chunks_tenant_idx" on "better_supabase"."import_chunks" ("org_id");
create index "import_chunks_open_idx" on "better_supabase"."import_chunks" ("run_id", "entity") where "status" <> 'done';


create table "better_supabase".import_run_issues (
  "id" uuid primary key default gen_random_uuid(),
  "run_id" uuid not null,
  "org_id" uuid not null,
  "source" text not null,
  "entity" text not null,
  "key" text not null,
  "kind" text not null,
  "code" text not null,
  "message" text not null,
  "created_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  constraint bsb_import_run_issues_kind check ("kind" in ('conflict', 'error', 'warning'))
);
create index import_run_issues_tenant_idx
  on "better_supabase".import_run_issues ("org_id");
create index import_run_issues_open_idx
  on "better_supabase".import_run_issues ("org_id", "source", "entity", "key")
  where "resolved_at" is null;
create index import_run_issues_run_idx
  on "better_supabase".import_run_issues ("run_id", "entity", "created_at", "id");
create index import_run_issues_page_idx
  on "better_supabase".import_run_issues ("run_id", "created_at", "id");
alter table "better_supabase".import_run_issues enable row level security;
revoke all on "better_supabase".import_run_issues from public, anon, authenticated;
grant all on "better_supabase".import_run_issues to service_role;

create table "better_supabase"."import_dry_run_keys" (
  "run_id" uuid not null,
  "org_id" uuid not null,
  "entity" text not null,
  "scope" text not null default '',
  "external_key" text not null,
  "action" text not null,
  "subject_type" text,
  "subject_id" text,
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "entity", "scope", "external_key"),
  constraint bsb_import_dry_run_keys_action check ("action" in ('create', 'update', 'unchanged', 'conflict', 'error'))
);
create index import_dry_run_keys_tenant_idx on "better_supabase"."import_dry_run_keys" ("org_id");
alter table "better_supabase"."import_dry_run_keys" enable row level security;
revoke all on "better_supabase"."import_dry_run_keys" from public, anon, authenticated;
grant all on "better_supabase"."import_dry_run_keys" to service_role;

create or replace function "better_supabase"."start_import_run"(tenant uuid, source text, options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_options jsonb := coalesce(start_import_run.options, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', start_import_run.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if start_import_run.source is null or start_import_run.source = '' then
    raise exception 'an import run needs a source' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if jsonb_typeof(coalesce(v_options -> 'scopeAliases', '[]'::jsonb)) <> 'array' then
    raise exception 'scopeAliases must be an array of { scope, of, entities }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    insert into "better_supabase"."import_runs" as r ("org_id", "source", "mapping", "dry_run", "full", "input_checksum", "correlation_id", "mapper_version", "scope_aliases", "plan", "lease_expires_at", "created_by")
    values (
      start_import_run.tenant,
      start_import_run.source,
      coalesce(v_options -> 'mapping', '{}'::jsonb),
      coalesce((v_options ->> 'dryRun')::boolean, false),
      coalesce((v_options ->> 'full')::boolean, false),
      v_options ->> 'inputChecksum',
      v_options ->> 'correlationId',
      nullif(v_options ->> 'mapperVersion', ''),
      coalesce(v_options -> 'scopeAliases', '[]'::jsonb),
      v_options -> 'plan',
      now() + interval '30 seconds',
      auth.uid()
    )
    returning r."id" into v_id;
  exception when unique_violation then
    raise exception 'an import of this source is already pending or running' using errcode = '55P03', hint = 'IMPORT_RUN_ACTIVE';
  end;
  return jsonb_build_object('id', v_id);
end;
$$;
revoke execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import_run"(uuid, text, jsonb) to authenticated, service_role;

-- The first release's entry point: a run without options.
create or replace function "better_supabase"."start_import"(tenant uuid, source text, mapping jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select "better_supabase"."start_import_run"(start_import.tenant, start_import.source, jsonb_build_object('mapping', coalesce(start_import.mapping, '{}'::jsonb)));
$$;
revoke execute on function "better_supabase"."start_import"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."start_import"(uuid, text, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."get_import_run"(id uuid, include_details boolean default true)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = get_import_run.id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."org_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."org_id", 'imports.manage'), false)) then
    raise exception 'not allowed to read this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if coalesce(get_import_run.include_details, true) then
    return jsonb_build_object('id', v_run."id", 'organizationId', v_run."org_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', v_run."errors", 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
  end if;
  return jsonb_build_object('id', v_run."id", 'organizationId', v_run."org_id", 'source', v_run."source", 'status', v_run."status", 'outcome', v_run."outcome", 'plan', v_run."plan", 'mapping', v_run."mapping", 'counts', v_run."counts", 'errors', '[]'::jsonb, 'dryRun', v_run."dry_run", 'full', v_run."full", 'inputChecksum', v_run."input_checksum", 'correlationId', v_run."correlation_id", 'mapperVersion', v_run."mapper_version", 'scopeAliases', v_run."scope_aliases", 'leaseUntil', v_run."lease_expires_at", 'heartbeatAt', v_run."heartbeat_at", 'stagingClosedAt', v_run."staging_closed_at", 'createdBy', v_run."created_by", 'createdAt', v_run."created_at", 'startedAt', v_run."started_at", 'finishedAt', v_run."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = v_run."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', 0
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = v_run."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_import_run"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."get_import_run"(uuid, boolean) to authenticated, service_role;

-- Newest first. filters is { source, status (each a value or a list), sort,
-- direction, facet, count, limit, after, paged, total, totalCap }
-- (ADR 0749).
create or replace function "better_supabase"."list_import_runs"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_import_runs.filters, '{}'::jsonb);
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
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('source', 'status') then
      raise exception 'facet is one of source, status' using errcode = '22023', hint = 'IMPORT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'source' then (r."source")::text when 'status' then (r."status")::text end) as v
      from "better_supabase"."import_runs" r
      where r."org_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
      select 1 from "better_supabase"."import_runs" r
      where r."org_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt') then
    raise exception 'sort is one of createdAt' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."org_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."org_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."org_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."org_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."org_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."org_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (
          r."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (r."created_at" > (v_after ->> 0)::timestamptz)
            or (r."created_at" = (v_after ->> 0)::timestamptz and r."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by r."created_at" asc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'IMPORT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', r."id", 'organizationId', r."org_id", 'source', r."source", 'status', r."status", 'outcome', r."outcome", 'plan', r."plan", 'mapping', r."mapping", 'counts', r."counts", 'errors', r."errors", 'dryRun', r."dry_run", 'full', r."full", 'inputChecksum', r."input_checksum", 'correlationId', r."correlation_id", 'mapperVersion', r."mapper_version", 'scopeAliases', r."scope_aliases", 'leaseUntil', r."lease_expires_at", 'heartbeatAt', r."heartbeat_at", 'stagingClosedAt', r."staging_closed_at", 'createdBy', r."created_by", 'createdAt', r."created_at", 'startedAt', r."started_at", 'finishedAt', r."finished_at", 'issues', (
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from "better_supabase".import_run_issues i
    where i."run_id" = r."id"
  ), 'chunks', (
    select jsonb_build_object(
      'pending', count(*) filter (where k."status" = 'pending'),
      'claimed', count(*) filter (where k."status" = 'claimed'),
      'done', count(*) filter (where k."status" = 'done'),
      'failed', count(*) filter (where k."status" = 'failed'),
      'bytes', coalesce(sum(pg_column_size(k."items")), 0)
    )
    from "better_supabase"."import_chunks" k
    where k."run_id" = r."id"
  )) as j, jsonb_build_array((r."created_at")::text, (r."id")::text) as k
    from (
      select * from "better_supabase"."import_runs" r
      where r."org_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (v_after is null or (r."created_at", r."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by r."created_at" desc, r."id" desc
      limit v_limit + 1
    ) r
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."import_runs" r
      where r."org_id" = list_import_runs.tenant
        and (
      not (
        v_filters -> 'source' is not null
        and jsonb_typeof(v_filters -> 'source') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'source') = 'array'
          and jsonb_array_length(v_filters -> 'source') = 0
        )
      )
      or (r."source")::text = any((case
        when jsonb_typeof(v_filters -> 'source') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'source'))
        else array[v_filters ->> 'source']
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
      or r."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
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
revoke execute on function "better_supabase"."list_import_runs"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_import_runs"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."cancel_import_run"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."import_runs";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = cancel_import_run.id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or v_run."org_id" in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_run."org_id", 'imports.manage'), false)) then
    raise exception 'not allowed to cancel this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'this import already finished' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "status" = 'canceled', "finished_at" = now()
  where r."id" = cancel_import_run.id;

  if v_run."dry_run" then
    delete from "better_supabase"."import_chunks" x where x."run_id" = cancel_import_run.id;
    delete from "better_supabase".import_run_issues i where i."run_id" = cancel_import_run.id;
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = cancel_import_run.id;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."cancel_import_run"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_import_run"(uuid) to authenticated, service_role;

-- The run moves from pending to running before the first batch, so a run
-- that dies mid-way is visible as running rather than pending.
create or replace function "better_supabase"."mark_import_running"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_runs" set "status" = 'running', "started_at" = now()
  where "id" = mark_import_running.id and "status" = 'pending';
  if not found then
    raise exception 'no pending import with this id' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."mark_import_running"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_import_running"(uuid) to service_role;

-- Closes a run whose rows the caller wrote itself (`defineImport` without a
-- target); `finish_import_run` closes a run that used `import_upsert_batch`.
create or replace function "better_supabase"."finish_import"(id uuid, status text, count integer, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_source text;
begin
  update "better_supabase"."import_runs" set "status" = finish_import.status,
    "finished_at" = now(),
    "counts" = case when finish_import.status = 'completed' then jsonb_build_object("source", jsonb_build_object('inserted', finish_import.count, 'updated', 0, 'unchanged', 0, 'conflicted', 0, 'missing', 0)) else "counts" end,
    "errors" = case when finish_import.error is null then "errors" else "errors" || jsonb_build_array(jsonb_build_object('entity', "source", 'key', null, 'code', 'IMPORT_ITEM_INVALID', 'message', finish_import.error)) end
  where "id" = finish_import.id
  returning "org_id", "source" into v_tenant, v_source;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if finish_import.status = 'failed' then
    null;
  else
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."finish_import"(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import"(uuid, text, integer, text) to service_role;

create or replace function "better_supabase"."import_note_issue"(run uuid, entity text, key text, kind text, code text, message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."org_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_note_issue.run;
  if v_tenant is null or import_note_issue.key is null or import_note_issue.key = '' then
    return;
  end if;
  insert into "better_supabase".import_run_issues ("run_id", "org_id", "source", "entity", "key", "kind", "code", "message")
  values (import_note_issue.run, v_tenant, v_source, import_note_issue.entity, import_note_issue.key, import_note_issue.kind, import_note_issue.code, import_note_issue.message);
end;
$$;

create or replace function "better_supabase"."import_note_warnings"(run uuid, entity text, warnings jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_warning jsonb;
begin
  if jsonb_typeof(import_note_warnings.warnings) is distinct from 'array' then
    return;
  end if;
  for v_warning in select value from jsonb_array_elements(import_note_warnings.warnings) loop
    perform "better_supabase"."import_note_issue"(
      import_note_warnings.run,
      import_note_warnings.entity,
      coalesce(v_warning ->> 'key', ''),
      'warning',
      coalesce(v_warning ->> 'code', 'IMPORT_WARNING'),
      coalesce(v_warning ->> 'message', '')
    );
  end loop;
end;
$$;
revoke execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) from public, anon, authenticated;
-- process_import_dry_run (security invoker, service role) re-records a dry
-- run's issues after its rollback.
grant execute on function "better_supabase"."import_note_issue"(uuid, text, text, text, text, text) to service_role;
grant execute on function "better_supabase"."import_note_warnings"(uuid, text, jsonb) to service_role;

create or replace function "better_supabase"."import_clear_issues"(run uuid, entity text, key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_source text;
begin
  select r."org_id", r."source" into v_tenant, v_source
  from "better_supabase"."import_runs" r where r."id" = import_clear_issues.run;
  if v_tenant is null then
    return;
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."org_id" = v_tenant and i."source" = v_source
    and i."entity" = import_clear_issues.entity and i."key" = import_clear_issues.key
    and i."resolved_at" is null;
end;
$$;
revoke execute on function "better_supabase"."import_clear_issues"(uuid, text, text) from public, anon, authenticated;

-- Pages the issues of one run by keyset on (created_at, id): pass the previous page's next_cursor as
-- after; there is no offset (ADR 1357). The total counts at most 10,000 rows and is null on a
-- keyset page, so a caller keeps the one it read on the first page.

create or replace function "better_supabase"."list_import_issues"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_issues.row_limit, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_total integer;
  v_rows jsonb;
  v_next text;
  v_found integer;
begin
  select r."org_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_issues.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import issues' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_issues.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  else
    select count(*) into v_total from (
      select 1 from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
      limit 10001
    ) c;
  end if;
  select coalesce(jsonb_agg(to_jsonb(t) - 'id' - 'n' order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."kind", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object(
    'rows', v_rows,
    'total', case when v_total is null then null else least(v_total, 10000) end,
    'capped', coalesce(v_total > 10000, false),
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_issues"(uuid, text, integer, text) to authenticated, service_role;

-- Every conflict of one run, paged by keyset on (created_at, id), where a batch's
-- conflictKeys stops at 100. Pass the previous page's next_cursor as after.
create or replace function "better_supabase"."list_import_conflicts"(run uuid, entity text default null, after text default null, row_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(list_import_conflicts.row_limit, 100), 1), 1000);
  v_after_at timestamptz;
  v_after_id uuid;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."org_id" into v_tenant from "better_supabase"."import_runs" r where r."id" = list_import_conflicts.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list import conflicts' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_conflicts.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('entity', t."entity", 'key', t."key", 'code', t."code", 'message', t."message", 'createdAt', t."created_at", 'resolvedAt', t."resolved_at") order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."code", i."message", i."created_at", i."resolved_at"
      from "better_supabase".import_run_issues i
      where i."run_id" = list_import_conflicts.run and i."kind" = 'conflict'
        and (list_import_conflicts.entity is null or i."entity" = list_import_conflicts.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object('rows', v_rows, 'next_cursor', case when v_found > v_limit then v_next else null end);
end;
$$;
revoke execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_import_conflicts"(uuid, text, text, integer) to authenticated, service_role;

-- Counts and the changed fields of a dry run, paged by position in the diff: pass the previous
-- page's next_cursor as after; there is no offset (ADR 1357).

create or replace function "better_supabase"."list_import_diff"(run uuid, entity text default null, row_limit integer default 50, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_counts jsonb;
  v_diff jsonb;
  v_limit integer := least(greatest(coalesce(list_import_diff.row_limit, 50), 1), 200);
  v_after integer := 0;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r."org_id", r."counts", r."diff" into v_tenant, v_counts, v_diff from "better_supabase"."import_runs" r where r."id" = list_import_diff.run;
  if v_tenant is null then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_tenant in (select better_supabase.member_organization_ids())) then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list the import diff' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if list_import_diff.after is not null then
    if list_import_diff.after !~ '^[0-9]{1,9}$' then
      raise exception 'after is not a cursor of this list' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_after := list_import_diff.after::integer;
  end if;
  select coalesce(jsonb_agg(d.value order by d.ord) filter (where d.n <= v_limit), '[]'::jsonb),
    count(*),
    max(d.ord::text) filter (where d.n = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.value, p.ord, row_number() over (order by p.ord) as n
    from (
      select e.value, e.ord
      from jsonb_array_elements(coalesce(v_diff, '[]'::jsonb)) with ordinality e(value, ord)
      where e.ord > v_after
        and (list_import_diff.entity is null or e.value ->> 'entity' = list_import_diff.entity)
      order by e.ord
      limit v_limit + 1
    ) p
  ) d;
  return jsonb_build_object(
    'counts', case when list_import_diff.entity is null then v_counts else coalesce(v_counts -> list_import_diff.entity, '{}'::jsonb) end,
    'rows', v_rows,
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_import_diff"(uuid, text, integer, text) to authenticated, service_role;

create or replace function "better_supabase"."resolve_import_conflict"(tenant uuid, source text, entity text, key text, action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_import_conflict.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to resolve an import conflict' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if resolve_import_conflict.action = 'keep' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = now()
    where x."org_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  elsif resolve_import_conflict.action = 'overwrite' then
    update "better_supabase"."import_records" x set "subject_imported_updated_at" = null, "owned_hash" = null
    where x."org_id" = resolve_import_conflict.tenant
      and x."source" = resolve_import_conflict.source
      and x."entity" = resolve_import_conflict.entity
      and x."external_key" = resolve_import_conflict.key;
  else
    raise exception 'action must be keep or overwrite' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  update "better_supabase".import_run_issues i set "resolved_at" = now()
  where i."org_id" = resolve_import_conflict.tenant
    and i."source" = resolve_import_conflict.source
    and i."entity" = resolve_import_conflict.entity
    and i."key" = resolve_import_conflict.key
    and i."kind" = 'conflict'
    and i."resolved_at" is null;
  get diagnostics v_resolved = row_count;
  return jsonb_build_object('action', resolve_import_conflict.action, 'resolved', v_resolved);
end;
$$;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to service_role;
revoke execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_import_conflict"(uuid, text, text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."import_integrity"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_checks jsonb := '[]'::jsonb;
  v_name text;
  v_severity text;
  v_count integer;
  v_ids jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', import_integrity.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to check this import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  for v_name, v_severity, v_count, v_ids in
    select 'duplicate_keys', 'error', count(*)::integer, coalesce(jsonb_agg(sample), '[]'::jsonb) from (
      select min(d."id"::text) as sample from "better_supabase"."import_records" d
      where d."org_id" = import_integrity.tenant
        and (import_integrity.source is null or d."source" = import_integrity.source)
      group by d."entity", d."external_key"
      having count(distinct d."subject_id") > 1
    ) q
  loop
    v_checks := v_checks || jsonb_build_array(jsonb_build_object(
      'name', v_name, 'severity', v_severity, 'count', v_count, 'ids', coalesce(v_ids, '[]'::jsonb)));
  end loop;
  return jsonb_build_object('checks', v_checks);
end;
$$;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to service_role;
revoke execute on function "better_supabase"."import_integrity"(uuid, text) from public, anon;
grant execute on function "better_supabase"."import_integrity"(uuid, text) to authenticated, service_role;

create table "better_supabase".import_sources (
  "id" text primary key,
  "label_key" text not null,
  "description_key" text not null,
  "file_types" text[] not null default '{}',
  "entities" text[] not null default '{}',
  "docs_link" text
);
alter table "better_supabase".import_sources enable row level security;
revoke all on "better_supabase".import_sources from public, anon, authenticated;
grant all on "better_supabase".import_sources to service_role;

create or replace function "better_supabase"."register_import_source"(id text, label_key text, description_key text, file_types text[], entities text[], docs_link text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'not allowed to register an import source' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  insert into "better_supabase".import_sources ("id", "label_key", "description_key", "file_types", "entities", "docs_link")
  values (register_import_source.id, register_import_source.label_key, register_import_source.description_key,
    coalesce(register_import_source.file_types, '{}'), coalesce(register_import_source.entities, '{}'), register_import_source.docs_link)
  on conflict ("id") do update set
    "label_key" = excluded."label_key",
    "description_key" = excluded."description_key",
    "file_types" = excluded."file_types",
    "entities" = excluded."entities",
    "docs_link" = excluded."docs_link";
end;
$$;
revoke execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) from public, anon, authenticated;
grant execute on function "better_supabase"."register_import_source"(text, text, text, text[], text[], text) to service_role;

create or replace function "better_supabase"."list_import_sources"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s."id", 'labelKey', s."label_key", 'descriptionKey', s."description_key",
    'fileTypes', s."file_types", 'entities', s."entities", 'docsLink', s."docs_link"
  ) order by s."id"), '[]'::jsonb)
  from "better_supabase".import_sources s
$$;
revoke execute on function "better_supabase"."list_import_sources"() from public, anon;
grant execute on function "better_supabase"."list_import_sources"() to authenticated, service_role;

-- Every run of the tenant, whoever started it: the CLI, an API or the UI.
-- Needs the permission that lists the tenant's runs.
create or replace function "better_supabase"."list_import_source_runs"(tenant uuid, source text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_import_source_runs.tenant, 'imports.manage'), false)) then
    raise exception 'not allowed to list imports' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', r."id", 'source', r."source", 'status', r."status", 'createdAt', r."created_at"
    ) order by r."created_at" desc), '[]'::jsonb)
    from "better_supabase"."import_runs" r
    where r."org_id" = list_import_source_runs.tenant
      and (list_import_source_runs.source is null or r."source" = list_import_source_runs.source)
  );
end;
$$;
revoke execute on function "better_supabase"."list_import_source_runs"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_import_source_runs"(uuid, text) to authenticated, service_role;


-- Writes the items of one entity: an unknown key inserts, an equal hash is
-- unchanged and writes nothing, a changed hash updates unless the row changed
-- after the last import (conflicted). Returns the counts and the item errors.
create or replace function "better_supabase"."import_apply_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_apply_batch.run;
  v_entity text := import_apply_batch.entity;
  v_items jsonb := import_apply_batch.items;
  v_run "better_supabase"."import_runs";
  v_item jsonb;
  v_call jsonb;
  v_key text;
  v_scope text;
  v_data jsonb;
  v_hash text;
  v_source_at timestamptz;
  v_diff jsonb := '[]'::jsonb;
  v_rec "better_supabase"."import_records";
  v_other text;
  v_found boolean;
  v_done boolean;
  v_subject_id text;
  v_subject_type text;
  v_current timestamptz;
  v_owned text;
  v_natural text;
  v_ref_map jsonb := '{}'::jsonb;
  v_resolved jsonb := '{}'::jsonb;
  v_out jsonb;
  v_subjects jsonb;
  v_subject jsonb;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
  v_conflicted integer := 0;
  v_conflict_keys jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_issue text;
  v_message text;
  v_hint text;
  v_isolate boolean := false;
  v_clear_keys text[] := '{}';
  v_known jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_slot text;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if v_entity <> all (array[]::text[]) then
    raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
  end if;
  if jsonb_typeof(v_items) <> 'array' then
    raise exception 'items must be an array of { key, scope, data, refs }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  v_ref_map := '{}'::jsonb;
  v_known := coalesce((
    select jsonb_object_agg(k."scope" || chr(31) || k."external_key", to_jsonb(k))
    from "better_supabase"."import_records" k
    where k."org_id" = v_run."org_id" and k."source" = v_run."source"
      and k."entity" = v_entity and k."role" = 'primary'
      and (k."scope", k."external_key") in (
        select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(v_items) e
      )
  ), '{}'::jsonb);

  -- Happy path runs the whole batch inside one subtransaction to avoid
  -- exceeding Postgres's 64-entry subtransaction cache; any failure rolls
  -- back and replays row-by-row with per-item isolation.
  loop
    v_diff := '[]'::jsonb;
    v_inserted := 0;
    v_updated := 0;
    v_unchanged := 0;
    v_conflicted := 0;
    v_conflict_keys := '[]'::jsonb;
    v_errors := '[]'::jsonb;
    v_warnings := '[]'::jsonb;
    v_clear_keys := '{}';
    v_seen := '{}'::jsonb;
    begin
      for v_item in
        select e.value from jsonb_array_elements(v_items) e
        order by e.value #>> '{data,orderBy}', e.value #>> '{data,readAt}', e.value ->> 'key'
      loop
        v_issue := null;
        v_key := v_item ->> 'key';
        v_scope := coalesce(v_item ->> 'scope', '');
        v_data := v_item -> 'data';

        if v_key is null or v_key = '' or jsonb_typeof(v_data) is distinct from 'object' then
          v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', 'IMPORT_ITEM_INVALID', 'message', 'an item needs a key and a data object'));
          perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', 'IMPORT_ITEM_INVALID', 'an item needs a key and a data object');
          continue;
        end if;

        

        if not v_isolate then
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."org_id" = v_run."org_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."org_id" = v_run."org_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("org_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."org_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."org_id" = v_run."org_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("org_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."org_id" = v_rec."org_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."org_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("org_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."org_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("org_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
        else
          begin
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from "better_supabase"."import_records" x
        where x."org_id" = v_run."org_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := encode(extensions.digest(v_data::text, 'sha256'), 'hex');
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        null;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."org_id" = v_run."org_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("org_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."org_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."org_id" = v_run."org_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("org_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."org_id" = v_rec."org_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        null;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."org_id", 'scope', v_scope);
        
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';

          v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("org_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."org_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("org_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  v_clear_keys := v_clear_keys || v_key;
  
      end if;
          exception when others then
            get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
            v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
            perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), v_message);
          end;
        end if;
      end loop;

      

      if cardinality(v_clear_keys) > 0 then
        update "better_supabase".import_run_issues i
        set "resolved_at" = now()
        where i."org_id" = v_run."org_id"
          and i."source" = v_run."source"
          and i."entity" = v_entity
          and i."key" = any (v_clear_keys)
          and i."resolved_at" is null;
      end if;

      exit;
    exception when others then
      if v_isolate then
        raise;
      end if;
      v_isolate := true;
    end;
  end loop;

  perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_warnings);

  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'unchanged', v_unchanged, 'conflicted', v_conflicted, 'errors', v_errors) || case when jsonb_array_length(v_conflict_keys) > 0 then jsonb_build_object('conflictKeys', v_conflict_keys) else '{}'::jsonb end || case when jsonb_array_length(v_diff) > 0 then jsonb_build_object('diff', v_diff) else '{}'::jsonb end || case when jsonb_array_length(v_warnings) > 0 then jsonb_build_object('warnings', v_warnings) else '{}'::jsonb end;
end;
$$;
revoke execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_apply_batch"(uuid, text, jsonb) to service_role;

-- Turns import mode on for the rest of the transaction (ADR 0141): the outbox
-- applies the imports.events policy, the audit log tags entries as
-- integration with the correlation id import:<run> (imports.audit decides rows
-- or one summary per entity) and ctx.importing() guards skip their side
-- effects. The setting is transaction-local and better_supabase.import_run()
-- only reports it to the service role, so no user session can turn it on.
create or replace function "better_supabase"."begin_import_session"(run uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_status text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can begin an import session' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  select r."status"::text into v_status from "better_supabase"."import_runs" r where r."id" = begin_import_session.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_status <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  perform set_config('better_supabase.import_run', begin_import_session.run::text, true);
  perform set_config('better_supabase.correlation_id', 'import:' || begin_import_session.run::text, true);
  perform set_config('better_supabase.import_events', '{}', true);
  perform set_config('better_supabase.import_audit', 'rows', true);
  return begin_import_session.run;
end;
$$;
revoke execute on function "better_supabase"."begin_import_session"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."begin_import_session"(uuid) to service_role;

-- The single write path of an import (service role). It begins the import
-- session for its writes and restores the caller's settings afterwards. A dry
-- run writes inside a subtransaction it rolls back, then keeps the counts.
create or replace function "better_supabase"."import_upsert_batch"(run uuid, entity text, items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := import_upsert_batch.run;
  v_entity text := import_upsert_batch.entity;
  v_run "better_supabase"."import_runs";
  v_result jsonb;
  v_row jsonb;
  v_name text;
  v_previous jsonb := '{}'::jsonb;
  v_before jsonb;
  v_keys jsonb := '[]'::jsonb;
  -- process_import_dry_run holds every batch of a dry run in one transaction
  -- and records the keys, issues and counts itself after its rollback.
  v_hold boolean := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '') = import_upsert_batch.run::text;
begin
  -- No row lock here: two batches of one run write at the same time, and the
  -- counts update at the end is the only statement that locks the run row.
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  v_hold := v_hold and v_run."dry_run";
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? v_entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = v_run_id
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    raise exception 'an earlier import wave still has open chunks' using errcode = '55000', hint = 'IMPORT_DEPENDENCY_OPEN';
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    v_previous := v_previous || jsonb_build_object(v_name, coalesce(current_setting(v_name, true), ''));
  end loop;
  perform "better_supabase"."begin_import_session"(v_run_id);

  if v_hold then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."org_id" = v_run."org_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
    v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."org_id" = v_run."org_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
    v_result := v_result || jsonb_build_object('keys', v_keys);
  elsif v_run."dry_run" then
    v_before := coalesce((
      select jsonb_object_agg(k."scope" || chr(31) || k."external_key", jsonb_build_object('hash', coalesce(k."content_hash", ''), 'subjectId', k."subject_id"))
      from "better_supabase"."import_records" k
      where k."org_id" = v_run."org_id" and k."source" = v_run."source"
        and k."entity" = v_entity and k."role" = 'primary'
        and (k."scope", k."external_key") in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);
    begin
      v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
      v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'error') then 'error'
            when exists (select 1 from "better_supabase".import_run_issues s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = 'conflict') then 'conflict'
            when m."id" is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m."content_hash", '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m."subject_type",
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m."subject_id")
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join "better_supabase"."import_records" m on m."org_id" = v_run."org_id" and m."source" = v_run."source"
          and m."entity" = v_entity and m."role" = 'primary'
          and m."scope" = i.scope and m."external_key" = i.key
      ), '[]'::jsonb);
      raise exception 'dry run' using errcode = 'BSDRY';
    exception when sqlstate 'BSDRY' then
      null;
    end;
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "org_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."org_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);
  else
    v_result := "better_supabase"."import_apply_batch"(v_run_id, v_entity, import_upsert_batch.items);
  end if;
  if not v_hold then

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
  end if;

  foreach v_name in array array['better_supabase.import_run', 'better_supabase.correlation_id', 'better_supabase.import_events', 'better_supabase.import_audit', 'better_supabase.search_deferred'] loop
    perform set_config(v_name, v_previous ->> v_name, true);
  end loop;

  if not v_hold then
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
  end if;
  return v_result || jsonb_build_object('dryRun', v_run."dry_run");
end;
$$;
revoke execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_upsert_batch"(uuid, text, jsonb) to service_role;

-- Bulk external key to subject. keys is an array of text, or of { key, scope,
-- role }; a scope that aliases another resolves through it.
create or replace function "better_supabase"."import_resolve"(run uuid, entity text, keys jsonb)
returns jsonb
language plpgsql
security definer
stable
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = import_resolve.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if jsonb_typeof(import_resolve.keys) <> 'array' then
    raise exception 'keys must be an array' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('key', q.key, 'scope', q.scope, 'role', q.role, 'subjectType', m."subject_type", 'subjectId', m."subject_id") order by q.ord)
    from (
      select k.ord,
        case when jsonb_typeof(k.value) = 'string' then k.value #>> '{}' else k.value ->> 'key' end as key,
        case when jsonb_typeof(k.value) = 'string' then '' else coalesce(k.value ->> 'scope', '') end as scope,
        case when jsonb_typeof(k.value) = 'string' then 'primary' else coalesce(k.value ->> 'role', 'primary') end as role
      from jsonb_array_elements(import_resolve.keys) with ordinality k(value, ord)
    ) q
    join lateral (
      select d."subject_type" as "subject_type", d."subject_id" as "subject_id", 0 as preference
      from "better_supabase"."import_dry_run_keys" d
      where v_run."dry_run" and d."run_id" = import_resolve.run and d."entity" = import_resolve.entity
        and d."external_key" = q.key and d."scope" = q.scope and q.role = 'primary'
        and d."action" <> 'error' and d."subject_id" is not null
      union all
      (select x."subject_type", x."subject_id", 1
      from "better_supabase"."import_records" x
      where x."org_id" = v_run."org_id" and x."source" = v_run."source"
        and x."entity" = import_resolve.entity and x."external_key" = q.key and x."role" = q.role
        and (x."scope" = q.scope or x."scope" in (
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = q.scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? import_resolve.entity)
        ))
      order by (x."scope" = q.scope) desc
      limit 1)
      order by 3
      limit 1
    ) m on true
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_resolve"(uuid, text, jsonb) to service_role;

-- Closes a run that wrote through import_upsert_batch. A full run marks the
-- records of its entities it didn't see, and never deletes them.
create or replace function "better_supabase"."finish_import_run"(run uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := finish_import_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_missing integer;
  v_total integer := 0;
  v_counts jsonb;
  v_outcome text := 'completed';
  v_expected integer;
  v_applied integer;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  if exists (select 1 from "better_supabase"."import_chunks" c where c."run_id" = v_run_id and c."status" <> 'done') then
    raise exception 'the import has chunks that are not done' using errcode = 'PT409', hint = 'IMPORT_CHUNKS_OPEN';
  end if;
  v_counts := v_run."counts";

  if v_run."full" then
    for v_entity in select k.key from jsonb_object_keys(v_run."counts") k(key) loop
      select count(*)::integer into v_missing from "better_supabase"."import_records" x
      where x."org_id" = v_run."org_id" and x."source" = v_run."source" and x."entity" = v_entity
        and x."role" = 'primary' and x."last_run_id" <> v_run_id
        and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."org_id" = v_run."org_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      if not v_run."dry_run" then
        update "better_supabase"."import_records" x set "went_missing_at" = coalesce(x."went_missing_at", now())
        where x."org_id" = v_run."org_id" and x."source" = v_run."source" and x."entity" = v_entity
          and x."last_run_id" <> v_run_id
          and x."scope" in (select y."scope" from "better_supabase"."import_records" y where y."org_id" = v_run."org_id" and y."source" = v_run."source" and y."entity" = v_entity and y."last_run_id" = v_run_id);
      end if;
      v_counts := jsonb_set(v_counts, array[v_entity, 'missing'], to_jsonb(v_missing));
    end loop;
  end if;

  if v_run."plan" is not null and jsonb_typeof(v_run."plan") = 'object' then
    -- The plan's entity counts; waves and unordered are its other keys.
    for v_entity in select k.key from jsonb_each(v_run."plan") k where jsonb_typeof(k.value) = 'number' loop
      v_expected := coalesce((v_run."plan" ->> v_entity)::integer, 0);
      v_applied := coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0)
        + coalesce((v_counts -> v_entity ->> 'unchanged')::integer, 0);
      if v_applied < v_expected then
        v_outcome := 'incomplete';
        v_counts := jsonb_set(coalesce(v_counts, '{}'::jsonb), array[v_entity, 'missing'], to_jsonb(v_expected - v_applied), true);
      end if;
    end loop;
  end if;
  if v_outcome = 'completed' and (
    jsonb_array_length(coalesce(v_run."errors", '[]'::jsonb)) > 0
    or exists (
      select 1 from jsonb_each(coalesce(v_counts, '{}'::jsonb)) v_entity_counts(key, value)
      where coalesce((v_entity_counts.value ->> 'conflicted')::integer, 0) > 0
    )
  ) then
    v_outcome := 'completed_with_issues';
  end if;

  update "better_supabase"."import_runs" r set "status" = 'completed', "outcome" = v_outcome, "finished_at" = now(), "counts" = v_counts
  where r."id" = v_run_id;

  if not v_run."dry_run" then
    for v_entity in select k.key from jsonb_object_keys(v_counts) k(key) loop
      v_total := v_total + coalesce((v_counts -> v_entity ->> 'inserted')::integer, 0) + coalesce((v_counts -> v_entity ->> 'updated')::integer, 0);
      null;
    end loop;
    null;
  else
    delete from "better_supabase"."import_dry_run_keys" d where d."run_id" = v_run_id;
  end if;
  return v_counts;
end;
$$;
revoke execute on function "better_supabase"."finish_import_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_import_run"(uuid) to service_role;

create or replace function "better_supabase"."heartbeat_import_run"(run uuid, seconds integer default 30)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_until timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can heartbeat an import' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_runs" r set "heartbeat_at" = now(), "lease_expires_at" = now() + make_interval(secs => greatest(heartbeat_import_run.seconds, 1))
  where r."id" = heartbeat_import_run.run and r."status" = 'running'
  returning r."lease_expires_at" into v_until;
  if v_until is null then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  return v_until;
end;
$$;
revoke execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."heartbeat_import_run"(uuid, integer) to service_role;

create or replace function "better_supabase"."import_ensure_ref"(tenant uuid, kind text, key text, defaults jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_created boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can ensure an import ref' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  if import_ensure_ref.kind is null or import_ensure_ref.key is null or import_ensure_ref.key = '' then
    raise exception 'a ref needs a kind and a key' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select r."id" into v_id from "better_supabase".import_refs r
  where r."org_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
  if v_id is null then
    insert into "better_supabase".import_refs ("org_id", "kind", "key", "payload")
    values (import_ensure_ref.tenant, import_ensure_ref.kind, import_ensure_ref.key, coalesce(import_ensure_ref.defaults, '{}'::jsonb))
    on conflict ("org_id", "kind", "key") do nothing
    returning "id" into v_id;
    v_created := v_id is not null;
    if v_id is null then
      select r."id" into v_id from "better_supabase".import_refs r
      where r."org_id" = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
    end if;
  end if;
  return jsonb_build_object(
    'id', v_id,
    'created', v_created,
    'warnings', case when v_created then jsonb_build_array(jsonb_build_object('code', 'IMPORT_REF_CREATED', 'kind', import_ensure_ref.kind, 'key', import_ensure_ref.key)) else '[]'::jsonb end
  );
end;
$$;
revoke execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."import_ensure_ref"(uuid, text, text, jsonb) to service_role;

create or replace function "better_supabase"."import_entities"()
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select array[]::text[] $$;
revoke execute on function "better_supabase"."import_entities"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_entities"() to service_role;


create or replace function "better_supabase"."rebase_import_records"(tenant uuid, source text, entities text[] default null, keys text[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can rebase import records' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_records" x
  set "subject_imported_updated_at" = coalesce((null), x."subject_imported_updated_at"),
      "owned_hash" = coalesce((null), x."owned_hash")
  where x."org_id" = rebase_import_records.tenant
    and x."source" = rebase_import_records.source
    and (rebase_import_records.entities is null or x."entity" = any (rebase_import_records.entities))
    and (rebase_import_records.keys is null or x."external_key" = any (rebase_import_records.keys));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."rebase_import_records"(uuid, text, text[], text[]) to service_role;


-- Queues one job per chunk of an entity's items, so a worker writes a large
-- import in batches; the dedupe key makes a retry harmless.
create or replace function "better_supabase"."enqueue_import_chunks"(run uuid, entity text, chunks integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_chunk integer;
  v_failed integer[];
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = enqueue_import_chunks.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if enqueue_import_chunks.chunks is null or enqueue_import_chunks.chunks < 1 then
    raise exception 'chunks must be at least 1' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select coalesce(array_agg(x."chunk"), '{}') into v_failed from "better_supabase"."import_chunks" x
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed';
  -- A failed chunk that still has its items goes back to pending, with a new
  -- job, so a retry reaches it.
  update "better_supabase"."import_chunks" x set "status" = 'pending', "claimed_at" = null,
    "done_at" = null, "result" = null
  where x."run_id" = enqueue_import_chunks.run and x."entity" = enqueue_import_chunks.entity
    and x."status" = 'failed' and x."items" is not null;
  for v_chunk in 0 .. enqueue_import_chunks.chunks - 1 loop
    if v_chunk = any (v_failed) then
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text || ':retry:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    else
      perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', v_run."id", 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk), dedupe_key => v_run."id"::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text, dedupe_running => false);
    end if;
  end loop;
  return enqueue_import_chunks.chunks;
end;
$$;
revoke execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."enqueue_import_chunks"(uuid, text, integer) to service_role;

-- Stores the items of one chunk of an entity, ready for a worker. Storing a chunk
-- again before it is done replaces its items; a done chunk is left as it is and
-- the answer is false.
create or replace function "better_supabase"."store_import_chunk"(run uuid, entity text, chunk integer, items jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = store_import_chunk.run;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."staging_closed_at" is not null then
    raise exception 'the import''s staging is closed; no more chunks are taken' using errcode = 'PT409', hint = 'IMPORT_STAGING_CLOSED';
  end if;
  if store_import_chunk.chunk is null or store_import_chunk.chunk < 0 or jsonb_typeof(store_import_chunk.items) is distinct from 'array' then
    raise exception 'a chunk has a number from 0 and an array of items' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  insert into "better_supabase"."import_chunks" ("run_id", "org_id", "entity", "chunk", "items")
  values (store_import_chunk.run, v_run."org_id", store_import_chunk.entity, store_import_chunk.chunk, store_import_chunk.items)
  on conflict ("run_id", "entity", "chunk") do update
    set "items" = excluded."items", "status" = 'pending', "claimed_at" = null, "result" = null, "done_at" = null
    where "better_supabase"."import_chunks"."status" <> 'done';
  return found;
end;
$$;
revoke execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."store_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- Marks a chunk failed with the message a worker gives, so a run can report it
-- instead of retrying it forever. Storing the chunk again makes it pending. A done
-- chunk stays done and the answer is false. A final failure (the queue's last
-- attempt) also fails the run with the chunk's message.

create or replace function "better_supabase"."fail_import_chunk"(run uuid, entity text, chunk integer, message text, final boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_message text := left(coalesce(fail_import_chunk.message, ''), 500);
begin
  update "better_supabase"."import_chunks" x set "status" = 'failed', "done_at" = now(),
    "result" = jsonb_build_object('failed', true, 'message', v_message)
  where x."run_id" = fail_import_chunk.run and x."entity" = fail_import_chunk.entity
    and x."chunk" = fail_import_chunk.chunk and x."status" in ('pending', 'claimed', 'failed');
  if not found then
    return false;
  end if;
  if coalesce(fail_import_chunk.final, false) then
    update "better_supabase"."import_runs" r set "status" = 'failed', "outcome" = 'failed', "finished_at" = now(),
      "errors" = r."errors" || jsonb_build_array(jsonb_build_object(
        'entity', fail_import_chunk.entity, 'key', null, 'code', 'IMPORT_CHUNK_FAILED',
        'message', 'chunk ' || fail_import_chunk.chunk::text || ': ' || v_message))
    where r."id" = fail_import_chunk.run and r."status" in ('pending', 'running');
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_import_chunk"(uuid, text, integer, text, boolean) to service_role;

-- Takes a pending chunk, or one whose claim is older than lease seconds (a worker
-- that died), and returns { entity, chunk, items }. Null when the chunk is done,
-- missing or held by a live worker. Rows another worker holds are skipped, not waited for.
create or replace function "better_supabase"."claim_import_chunk"(run uuid, entity text, chunk integer, lease integer default 300)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_items jsonb;
begin
  with pick as (
    select x."run_id", x."entity", x."chunk"
    from "better_supabase"."import_chunks" x
    where x."run_id" = claim_import_chunk.run and x."entity" = claim_import_chunk.entity and x."chunk" = claim_import_chunk.chunk
      and x."items" is not null
      and (x."status" = 'pending' or (x."status" = 'claimed' and x."claimed_at" < now() - make_interval(secs => greatest(claim_import_chunk.lease, 1))))
    for update skip locked
  )
  update "better_supabase"."import_chunks" x set "status" = 'claimed', "claimed_at" = now()
  from pick
  where x."run_id" = pick."run_id" and x."entity" = pick."entity" and x."chunk" = pick."chunk"
  returning x."items" into v_items;
  if v_items is null then
    return null;
  end if;
  return jsonb_build_object('entity', claim_import_chunk.entity, 'chunk', claim_import_chunk.chunk, 'items', v_items);
end;
$$;
revoke execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_import_chunk"(uuid, text, integer, integer) to service_role;

-- Marks a claimed chunk done and keeps what its batch answered. Its items are
-- written, so they are dropped.
create or replace function "better_supabase"."complete_import_chunk"(run uuid, entity text, chunk integer, result jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = complete_import_chunk.result, "items" = null
  where x."run_id" = complete_import_chunk.run and x."entity" = complete_import_chunk.entity
    and x."chunk" = complete_import_chunk.chunk and x."status" = 'claimed';
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_import_chunk"(uuid, text, integer, jsonb) to service_role;

-- One worker step: claim the chunk, write it with import_upsert_batch and mark it
-- done, in one transaction, so a failure leaves the chunk pending for the next try.
-- A chunk that is done answers what its batch answered; one that is missing or
-- held by another worker, or of a run that is not running, answers { skipped: true };
-- one marked failed answers { failed: true, message }. A chunk whose earlier wave
-- is still open is queued again with a delay and answers { waiting: true }.
create or replace function "better_supabase"."process_import_chunk"(run uuid, entity text, chunk integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
  v_done jsonb;
  v_claim jsonb;
  v_result jsonb;
begin
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'done';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('done', true);
  end if;
  select x."result" into v_done from "better_supabase"."import_chunks" x
  where x."run_id" = process_import_chunk.run and x."entity" = process_import_chunk.entity
    and x."chunk" = process_import_chunk.chunk and x."status" = 'failed';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('failed', true);
  end if;
  select * into v_run from "better_supabase"."import_runs" r where r."id" = process_import_chunk.run;
  if not found or v_run."status" <> 'running' then
    return jsonb_build_object('skipped', true);
  end if;
  if coalesce((v_run."plan" ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(v_run."plan" -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as w(wave, n)
      where w.wave ? process_import_chunk.entity and exists (
        select 1 from jsonb_array_elements(v_run."plan" -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join "better_supabase"."import_chunks" c on c."run_id" = process_import_chunk.run
          and c."entity" = dep.entity and c."status" <> 'done'
        where earlier.n < w.n)) then
    perform "better_supabase"."enqueue_job"(queue => 'imports', payload => jsonb_build_object('run', process_import_chunk.run, 'entity', process_import_chunk.entity, 'chunk', process_import_chunk.chunk), delay => 10, dedupe_key => process_import_chunk.run::text || ':' || process_import_chunk.entity || ':' || process_import_chunk.chunk::text || ':wait:' || extract(epoch from clock_timestamp())::text, dedupe_running => false);
    return jsonb_build_object('waiting', true);
  end if;
  v_claim := "better_supabase"."claim_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk);
  if v_claim is null then
    return jsonb_build_object('skipped', true);
  end if;
  v_result := "better_supabase"."import_upsert_batch"(process_import_chunk.run, process_import_chunk.entity, v_claim -> 'items');
  perform "better_supabase"."complete_import_chunk"(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk, v_result);
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_chunk"(uuid, text, integer) to service_role;

-- How many chunks of a run are pending, claimed and done, so a caller knows when to
-- finish the run.
create or replace function "better_supabase"."import_chunk_progress"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'pending', count(*) filter (where x."status" = 'pending'),
    'claimed', count(*) filter (where x."status" = 'claimed'),
    'done', count(*) filter (where x."status" = 'done'),
    'failed', count(*) filter (where x."status" = 'failed'),
    'stagingClosed', exists (
      select 1 from "better_supabase"."import_runs" r
      where r."id" = import_chunk_progress.run and r."staging_closed_at" is not null)
  )
  from "better_supabase"."import_chunks" x
  where x."run_id" = import_chunk_progress.run
$$;
revoke execute on function "better_supabase"."import_chunk_progress"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_progress"(uuid) to service_role;

-- Marks that every chunk of a run is stored: store_import_chunk refuses new
-- ones with IMPORT_STAGING_CLOSED, and with chunks.requireClosedStaging
-- finish_import_run waits for it. Closing again keeps the first time; a run
-- that is not pending or running answers IMPORT_RUN_NOT_RUNNING.
create or replace function "better_supabase"."close_import_staging"(run uuid)
returns timestamptz
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."import_runs";
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = close_import_staging.run for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if v_run."status" not in ('pending', 'running') then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;
  update "better_supabase"."import_runs" r set "staging_closed_at" = coalesce(r."staging_closed_at", now())
  where r."id" = close_import_staging.run
  returning r."staging_closed_at" into v_run."staging_closed_at";
  return v_run."staging_closed_at";
end;
$$;
revoke execute on function "better_supabase"."close_import_staging"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."close_import_staging"(uuid) to service_role;

-- Writes every pending chunk of a dry run in one transaction and rolls it back
-- at the end, so a later entity resolves the rows an earlier one would create
-- (ADR 1294). Store all chunks first; the call is as long as the whole import.
-- It locks the run and its chunks for the whole call, so a second call waits
-- and a queue worker's process_import_chunk skips them; don't also enqueue the
-- chunks of a dry run.
create or replace function "better_supabase"."process_import_dry_run"(run uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := process_import_dry_run.run;
  v_run "better_supabase"."import_runs";
  v_entity text;
  v_chunk record;
  v_result jsonb;
  v_keys jsonb;
  v_row jsonb;
  v_entry jsonb;
  v_found jsonb := '[]'::jsonb;
  v_message text;
  v_hint text;
  v_processed integer := 0;
  v_failed integer := 0;
  v_previous text := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '');
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id for update;
  if not found then
    raise exception 'import not found' using errcode = 'P0002', hint = 'IMPORT_NOT_FOUND';
  end if;
  if not v_run."dry_run" then
    raise exception 'only a dry run writes its chunks in one rolled-back transaction' using errcode = '22023', hint = 'IMPORT_NOT_DRY_RUN';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'the import is not running' using errcode = 'PT409', hint = 'IMPORT_RUN_NOT_RUNNING';
  end if;

  -- A chunk a worker claimed within the default lease is still being written
  -- in another transaction, so its rows would be missing here.
  if exists (
    select 1 from "better_supabase"."import_chunks" x
    where x."run_id" = v_run_id and x."status" = 'claimed'
      and x."claimed_at" >= now() - interval '300 seconds'
  ) then
    raise exception 'a worker holds a chunk of this dry run; process a dry run with process_import_dry_run only' using errcode = 'PT409', hint = 'IMPORT_DRY_RUN_BUSY';
  end if;
  -- Locked outside the rolled-back block, so the locks outlive its rollback.
  perform 1 from "better_supabase"."import_chunks" x
  where x."run_id" = v_run_id and x."status" in ('pending', 'claimed') and x."items" is not null
  for update;

  perform set_config('better_supabase.import_dry_run_hold', v_run_id::text, true);
  begin
    for v_chunk in
      select x."entity" as entity, x."chunk" as chunk
      from "better_supabase"."import_chunks" x
      left join lateral (
        select w.n from jsonb_array_elements(case when jsonb_typeof(v_run."plan" -> 'waves') = 'array' then v_run."plan" -> 'waves' else '[]'::jsonb end) with ordinality as w(wave, n)
        where w.wave ? x."entity"
        limit 1
      ) wave on true
      left join lateral (
        select min(o."created_at") as first_at from "better_supabase"."import_chunks" o
        where o."run_id" = v_run_id and o."entity" = x."entity"
      ) staged on true
      where x."run_id" = v_run_id and x."status" = 'pending' and x."items" is not null
      order by wave.n nulls last, staged.first_at, x."entity", x."chunk"
    loop
      begin
        v_result := "better_supabase"."process_import_chunk"(v_run_id, v_chunk.entity, v_chunk.chunk);
        v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'result', v_result));
      exception when others then
        get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
        -- A chunk whose earlier wave failed stays pending.
        if v_hint is distinct from 'IMPORT_DEPENDENCY_OPEN' then
          v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'failed', true, 'message', v_message));
        end if;
      end;
    end loop;
    raise exception 'dry run' using errcode = 'BSDRY';
  exception when sqlstate 'BSDRY' then
    null;
  end;
  perform set_config('better_supabase.import_dry_run_hold', v_previous, true);

  for v_entry in select e.value from jsonb_array_elements(v_found) e loop
    v_entity := v_entry ->> 'entity';
    if coalesce((v_entry ->> 'failed')::boolean, false) then
      perform "better_supabase"."fail_import_chunk"(v_run_id, v_entity, (v_entry ->> 'chunk')::integer, v_entry ->> 'message');
      v_failed := v_failed + 1;
      continue;
    end if;
    v_result := v_entry -> 'result';
    if coalesce((v_result ->> 'skipped')::boolean, false) then
      continue;
    end if;
    v_keys := coalesce(v_result -> 'keys', '[]'::jsonb);
    v_result := v_result - 'keys';
    update "better_supabase"."import_chunks" x set "status" = 'done', "done_at" = now(), "result" = v_result, "items" = null, "claimed_at" = null
    where x."run_id" = v_run_id and x."entity" = v_entity and x."chunk" = (v_entry ->> 'chunk')::integer
      and x."status" in ('pending', 'claimed');
    if not found then
      continue;
    end if;
    
    insert into "better_supabase"."import_dry_run_keys" ("run_id", "org_id", "entity", "scope", "external_key", "action", "subject_type", "subject_id")
    select v_run_id, v_run."org_id", v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict ("run_id", "entity", "scope", "external_key") do update
      set "action" = excluded."action", "subject_type" = excluded."subject_type", "subject_id" = excluded."subject_id";
    v_result := v_result || jsonb_build_object('keys', v_keys);

  if v_run."dry_run" then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_result -> 'warnings');
  end if;
    update "better_supabase"."import_runs" r set
    "counts" = jsonb_set(r."counts", array[v_entity], jsonb_build_object(
      'inserted', coalesce(r."counts" -> v_entity ->> 'inserted', '0')::integer + coalesce((v_result ->> 'inserted')::integer, 0),
      'updated', coalesce(r."counts" -> v_entity ->> 'updated', '0')::integer + coalesce((v_result ->> 'updated')::integer, 0),
      'unchanged', coalesce(r."counts" -> v_entity ->> 'unchanged', '0')::integer + coalesce((v_result ->> 'unchanged')::integer, 0),
      'conflicted', coalesce(r."counts" -> v_entity ->> 'conflicted', '0')::integer + coalesce((v_result ->> 'conflicted')::integer, 0),
      'missing', coalesce((r."counts" -> v_entity ->> 'missing')::integer, 0)
    )),
    "errors" = r."errors" || coalesce(v_result -> 'errors', '[]'::jsonb),
    "diff" = (select coalesce(jsonb_agg(d.value), '[]'::jsonb) from (
      select value from jsonb_array_elements(r."diff" || coalesce(v_result -> 'diff', '[]'::jsonb)) value limit 100
    ) d)
  where r."id" = v_run_id;
    v_processed := v_processed + 1;
  end loop;

  return jsonb_build_object('processed', v_processed, 'failed', v_failed,
    'counts', (select r."counts" from "better_supabase"."import_runs" r where r."id" = v_run_id));
end;
$$;
revoke execute on function "better_supabase"."process_import_dry_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."process_import_dry_run"(uuid) to service_role;

-- The imports job of maintenance(): drops the items of chunks whose run ended
-- and of failed chunks older than keepFailedItems.
create or replace function "better_supabase"."import_chunk_maintenance"()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_canceled integer := 0;
  v_failed integer := 0;
  v_cleared integer;
  v_stale "better_supabase"."import_runs";
begin
  update "better_supabase"."import_chunks" x set "items" = null
  where x."items" is not null
    and (x."run_id" in (
        select r."id" from "better_supabase"."import_runs" r
        where r."status" in ('completed', 'canceled')
          or (r."status" = 'failed' and r."finished_at" < now() - interval '7 days'))
      or (x."status" = 'failed' and x."done_at" < now() - interval '7 days'));
  get diagnostics v_cleared = row_count;
  return jsonb_build_object('cleared', v_cleared, 'canceled', v_canceled, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."import_chunk_maintenance"() from public, anon, authenticated;
grant execute on function "better_supabase"."import_chunk_maintenance"() to service_role;

-- Clears the content hash of the records of a source (and entity) that a run of
-- another mapper version last wrote, so the next import treats them as changed and
-- rewrites them through their target (a row a user changed since stays as it is, as
-- for any changed hash). Returns how many records it cleared.
create or replace function "better_supabase"."reapply_import_records"(tenant uuid, source text, mapper_version text, entity text default null)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  update "better_supabase"."import_records" x set "content_hash" = ''
  where x."org_id" = reapply_import_records.tenant and x."source" = reapply_import_records.source
    and (reapply_import_records.entity is null or x."entity" = reapply_import_records.entity)
    and x."content_hash" <> ''
    and (select r."mapper_version" from "better_supabase"."import_runs" r where r."id" = x."last_run_id") is distinct from reapply_import_records.mapper_version;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reapply_import_records"(uuid, text, text, text) to service_role;

-- The record map of a source as { entity, scope, key, role, hash, subjectType,
-- subjectId }, one object per record in key order, so a caller can compare what the
-- source sends with what was imported without reading the rows.
create or replace function "better_supabase"."export_import_hashes"(tenant uuid, source text, entity text default null)
returns setof jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('entity', x."entity", 'scope', x."scope", 'key', x."external_key", 'role', x."role",
    'hash', x."content_hash", 'subjectType', x."subject_type", 'subjectId', x."subject_id")
  from "better_supabase"."import_records" x
  where x."org_id" = export_import_hashes.tenant and x."source" = export_import_hashes.source
    and (export_import_hashes.entity is null or x."entity" = export_import_hashes.entity)
  order by x."entity", x."scope", x."external_key", x."role"
$$;
revoke execute on function "better_supabase"."export_import_hashes"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes"(uuid, text, text) to service_role;

-- Keyset-paginated record map of a source as typed columns, avoiding jsonb
-- construction and unbounded scans on large imports.
create or replace function "better_supabase"."export_import_hashes_page"(
  p_tenant_id uuid,
  p_source text,
  p_entity text default null,
  p_role text default null,
  p_after_entity text default null,
  p_after_scope text default null,
  p_after_key text default null,
  p_limit integer default 1000
)
returns table (
  entity text,
  scope text,
  external_key text,
  role text,
  content_hash text,
  subject_type text,
  subject_id text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    x."entity" as entity,
    x."scope" as scope,
    x."external_key" as external_key,
    x."role" as role,
    x."content_hash" as content_hash,
    x."subject_type" as subject_type,
    x."subject_id" as subject_id
  from "better_supabase"."import_records" x
  where x."org_id" = export_import_hashes_page.p_tenant_id
    and x."source" = export_import_hashes_page.p_source
    and (export_import_hashes_page.p_entity is null or x."entity" = export_import_hashes_page.p_entity)
    and (export_import_hashes_page.p_role is null or x."role" = export_import_hashes_page.p_role)
    and (
      export_import_hashes_page.p_after_entity is null
      or (x."entity", x."scope", x."external_key") > (
        export_import_hashes_page.p_after_entity,
        coalesce(export_import_hashes_page.p_after_scope, ''),
        coalesce(export_import_hashes_page.p_after_key, '')
      )
    )
  order by x."entity", x."scope", x."external_key", x."role"
  limit least(greatest(coalesce(export_import_hashes_page.p_limit, 1000), 1), 10000)
$$;
revoke execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."import_runs" as restrictive
  for select to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_runs" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_runs" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_runs" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."import_records" as restrictive
  for select to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."import_records" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."import_records" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."import_records" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_064_imports.sql
-- better-supabase module: imports
-- @bsb-block-data imports
-- @bsb-hash sha256:b3b70731ac2580c40b791bbb3edbc34cb118577647dc2108cf4866a587c981b2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('imports', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
