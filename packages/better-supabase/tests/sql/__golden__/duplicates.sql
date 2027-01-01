-- ==== alone: schema supabase/schemas/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block duplicates@1 managed
-- @bsb-hash sha256:cc8e685ba1e17381304e3e40a1690d0b5755adad454bd6ccc20d78221e2e9426
-- Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Duplicates: matching rules per record type, a queue of candidate pairs, and a
-- merge that moves every reference to the survivor in one transaction.

-- Two records of one type that look like the same thing, found by scan_duplicates.
-- record_a sorts before record_b. reasons holds the match keys that agree.
create table "better_supabase"."duplicate_candidates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "record_a" text not null,
  "record_b" text not null,
  "reasons" text[] not null,
  "status" text not null default 'open' constraint bsb_duplicate_candidates_status_check check ("status" in ('open', 'rejected', 'merged', 'stale')),
  "decided_by" uuid,
  "decided_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_duplicate_candidates_check check ("record_a" < "record_b"),
  unique ("tenant_id", "subject_type", "record_a", "record_b")
);
create index "duplicate_candidates_status_idx" on "better_supabase"."duplicate_candidates" ("tenant_id", "subject_type", "status");
alter table "better_supabase"."duplicate_candidates" enable row level security;
revoke all on "better_supabase"."duplicate_candidates" from public, anon, authenticated;
grant select on "better_supabase"."duplicate_candidates" to authenticated;
grant all on "better_supabase"."duplicate_candidates" to service_role;
create policy bsb_duplicate_candidates_read on "better_supabase"."duplicate_candidates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))));

-- One row per merged record: the survivor it was folded into and the record as
-- it was. resolve_merged_record follows these rows. Only the functions read it,
-- because the snapshot holds the whole record.
create table "better_supabase"."duplicate_merges" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "survivor_id" text not null,
  "merged_id" text not null,
  "snapshot" jsonb not null,
  "merged_by" uuid default auth.uid(),
  "merged_at" timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "merged_id")
);
create index "duplicate_merges_survivor_idx" on "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id");
alter table "better_supabase"."duplicate_merges" enable row level security;
revoke all on "better_supabase"."duplicate_merges" from public, anon, authenticated;
grant all on "better_supabase"."duplicate_merges" to service_role;

-- Finds records of one type (all types when subject_type is null) that agree on
-- a match key and queues each pair once. A pair already decided stays decided.
-- max_pairs caps the pairs one key adds in one call (default 1000). Returns
-- how many candidates it added or widened.
create or replace function "better_supabase"."scan_duplicates"(tenant uuid, subject_type text default null, max_pairs integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type text;
  v_max integer := least(greatest(coalesce(scan_duplicates.max_pairs, 1000), 1), 10000);
  v_added integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', scan_duplicates.tenant, 'duplicates.manage'), false)) then
    raise exception 'not allowed to scan for duplicates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if scan_duplicates.subject_type is not null then
  if scan_duplicates.subject_type is null or scan_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  end if;
  for v_type in select t from unnest(array[]::text[]) t where scan_duplicates.subject_type is null or t = scan_duplicates.subject_type loop
  end loop;
  return jsonb_build_object('added', v_total);
end;
$$;
revoke execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) from public, anon;
grant execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) to authenticated, service_role;

-- The candidate pairs of an organization, newest first, where the caller can
-- read both records, a page at a time. status defaults to open. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_candidates"(tenant uuid, subject_type text default null, status text default 'open', page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_duplicate_candidates.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_candidates.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_candidates.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_candidates.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_candidates' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'recordA', x."record_a", 'recordB', x."record_b", 'reasons', to_jsonb(x."reasons"), 'status', x."status", 'decidedBy', x."decided_by", 'decidedAt', x."decided_at", 'createdAt', x."created_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_candidates" y
    where y."tenant_id" = list_duplicate_candidates.tenant
      and (list_duplicate_candidates.subject_type is null or y."subject_type" = list_duplicate_candidates.subject_type)
      and y."status" = coalesce(list_duplicate_candidates.status, 'open')
      and (v_after_at is null or (y."created_at", y."id") < (v_after_at, v_after_id))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true))
    order by y."created_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'createdAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) to authenticated, service_role;

-- Marks an open candidate as not a duplicate. A later scan does not queue it again.
create or replace function "better_supabase"."dismiss_duplicate"(candidate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = dismiss_duplicate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.manage'), false)) then
    raise exception 'not allowed to dismiss duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  update "better_supabase"."duplicate_candidates" x set "status" = 'rejected', "decided_by" = auth.uid(), "decided_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'recordA', v_row."record_a", 'recordB', v_row."record_b", 'reasons', to_jsonb(v_row."reasons"), 'status', v_row."status", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."dismiss_duplicate"(uuid) from public, anon;
grant execute on function "better_supabase"."dismiss_duplicate"(uuid) to authenticated, service_role;

-- Folds record drop into record keep in one transaction: fill columns, the
-- declared references and every installed module's rows (comments, attachments,
-- tags and the rest) move to keep, the merge is recorded with a snapshot of drop,
-- and drop is deleted unless the type sets drop to keep.
create or replace function "better_supabase"."merge_duplicates"(tenant uuid, subject_type text, keep text, drop text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_snapshot jsonb;
  v_merge "better_supabase"."duplicate_merges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if merge_duplicates.subject_type is null or merge_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'duplicates.merge'), false)) then
    raise exception 'not allowed to merge records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if merge_duplicates.keep = merge_duplicates.drop then
    raise exception 'keep and drop must be different records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
      and x."merged_id" in (merge_duplicates.keep, merge_duplicates.drop)
  ) then
    raise exception 'one of the records was already merged into another' using errcode = 'PT409', hint = 'DUPLICATE_ALREADY_MERGED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true)) then
    raise exception 'not allowed to merge these records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_duplicate_merge_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop;
    end if;
  end;
  insert into "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id", "merged_id", "snapshot")
  values (merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop, v_snapshot)
  returning * into v_merge;
  update "better_supabase"."duplicate_candidates" x set "status" = 'merged', "decided_by" = auth.uid(), "decided_at" = now()
  where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
    and x."record_a" = least(merge_duplicates.keep, merge_duplicates.drop)
    and x."record_b" = greatest(merge_duplicates.keep, merge_duplicates.drop)
    and x."status" in ('open', 'stale');
  null;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_duplicate_merge_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_merge."id";
    end if;
  end;
  return jsonb_build_object('id', v_merge."id", 'organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'survivorId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'snapshot', v_merge."snapshot", 'mergedBy', v_merge."merged_by", 'mergedAt', v_merge."merged_at");
end;
$$;
revoke execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) to authenticated, service_role;

-- Merges an open candidate: keep is one of its two records, the other is
-- folded into it.
create or replace function "better_supabase"."merge_duplicate_candidate"(candidate_id uuid, keep text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = merge_duplicate_candidate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  if merge_duplicate_candidate.keep not in (v_row."record_a", v_row."record_b") then
    raise exception 'keep must be one of the candidate''s two records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  return "better_supabase"."merge_duplicates"(
    v_row."tenant_id", v_row."subject_type", merge_duplicate_candidate.keep,
    case when merge_duplicate_candidate.keep = v_row."record_a" then v_row."record_b" else v_row."record_a" end
  );
end;
$$;
revoke execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) to authenticated, service_role;

-- Follows a merged id to the record that survived, through any number of
-- merges. An id that was never merged answers as itself.
create or replace function "better_supabase"."resolve_merged_record"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := resolve_merged_record.subject_id;
  v_next text;
  v_hops integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_merged_record.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  loop
    select x."survivor_id" into v_next from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = resolve_merged_record.tenant
      and x."subject_type" = resolve_merged_record.subject_type and x."merged_id" = v_id;
    exit when v_next is null or v_hops >= 20;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return jsonb_build_object('subjectType', resolve_merged_record.subject_type, 'subjectId', v_id, 'merged', v_hops > 0, 'requestedId', resolve_merged_record.subject_id);
end;
$$;
revoke execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) to authenticated, service_role;

-- The merges of an organization, newest first, a page at a time. The snapshot
-- of the merged record shows only to a caller who may merge. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_merges"(tenant uuid, subject_type text default null, page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_may boolean;
  v_size integer := least(greatest(coalesce(list_duplicate_merges.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_merges.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_merges.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_merges.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_merges' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  v_may := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.merge'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'survivorId', x."survivor_id", 'mergedId', x."merged_id", 'snapshot', case when v_may then x."snapshot" end, 'mergedBy', x."merged_by", 'mergedAt', x."merged_at") order by x."merged_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_merges" y
    where y."tenant_id" = list_duplicate_merges.tenant
      and (list_duplicate_merges.subject_type is null or y."subject_type" = list_duplicate_merges.subject_type)
      and (v_after_at is null or (y."merged_at", y."id") < (v_after_at, v_after_id))
    order by y."merged_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'mergedAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."duplicate_candidates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."duplicate_candidates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."duplicate_candidates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."duplicate_candidates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What duplicates declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_duplicates"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"duplicates","level":3,"operations":{"read":"duplicates.read","manage":"duplicates.manage","merge":"duplicates.merge"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_duplicates"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_duplicates"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block-data duplicates
-- @bsb-hash sha256:8986176901345b4f8a47c86c1f03274c444e5bfa05d9d2b4824e3f59ed8d1994
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('duplicates', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block duplicates@1 managed
-- @bsb-hash sha256:f6185b689c1a1a57288e349cfe7e09218864b24acc50a47dbd56e69db4d671e5
-- Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Duplicates: matching rules per record type, a queue of candidate pairs, and a
-- merge that moves every reference to the survivor in one transaction.

-- Two records of one type that look like the same thing, found by scan_duplicates.
-- record_a sorts before record_b. reasons holds the match keys that agree.
create table "better_supabase"."duplicate_candidates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "record_a" text not null,
  "record_b" text not null,
  "reasons" text[] not null,
  "status" text not null default 'open' constraint bsb_duplicate_candidates_status_check check ("status" in ('open', 'rejected', 'merged', 'stale')),
  "decided_by" uuid,
  "decided_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_duplicate_candidates_check check ("record_a" < "record_b"),
  unique ("tenant_id", "subject_type", "record_a", "record_b")
);
create index "duplicate_candidates_status_idx" on "better_supabase"."duplicate_candidates" ("tenant_id", "subject_type", "status");
alter table "better_supabase"."duplicate_candidates" enable row level security;
revoke all on "better_supabase"."duplicate_candidates" from public, anon, authenticated;
grant select on "better_supabase"."duplicate_candidates" to authenticated;
grant all on "better_supabase"."duplicate_candidates" to service_role;
create policy bsb_duplicate_candidates_read on "better_supabase"."duplicate_candidates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))));

-- One row per merged record: the survivor it was folded into and the record as
-- it was. resolve_merged_record follows these rows. Only the functions read it,
-- because the snapshot holds the whole record.
create table "better_supabase"."duplicate_merges" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "survivor_id" text not null,
  "merged_id" text not null,
  "snapshot" jsonb not null,
  "merged_by" uuid default auth.uid(),
  "merged_at" timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "merged_id")
);
create index "duplicate_merges_survivor_idx" on "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id");
alter table "better_supabase"."duplicate_merges" enable row level security;
revoke all on "better_supabase"."duplicate_merges" from public, anon, authenticated;
grant all on "better_supabase"."duplicate_merges" to service_role;

-- Finds records of one type (all types when subject_type is null) that agree on
-- a match key and queues each pair once. A pair already decided stays decided.
-- max_pairs caps the pairs one key adds in one call (default 1000). Returns
-- how many candidates it added or widened.
create or replace function "better_supabase"."scan_duplicates"(tenant uuid, subject_type text default null, max_pairs integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type text;
  v_max integer := least(greatest(coalesce(scan_duplicates.max_pairs, 1000), 1), 10000);
  v_added integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', scan_duplicates.tenant, 'duplicates.manage'), false)) then
    raise exception 'not allowed to scan for duplicates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if scan_duplicates.subject_type is not null then
  if scan_duplicates.subject_type is null or scan_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  end if;
  for v_type in select t from unnest(array[]::text[]) t where scan_duplicates.subject_type is null or t = scan_duplicates.subject_type loop
  end loop;
  return jsonb_build_object('added', v_total);
end;
$$;
revoke execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) from public, anon;
grant execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) to authenticated, service_role;

-- The candidate pairs of an organization, newest first, where the caller can
-- read both records, a page at a time. status defaults to open. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_candidates"(tenant uuid, subject_type text default null, status text default 'open', page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_duplicate_candidates.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_candidates.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_candidates.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_candidates.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_candidates' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'recordA', x."record_a", 'recordB', x."record_b", 'reasons', to_jsonb(x."reasons"), 'status', x."status", 'decidedBy', x."decided_by", 'decidedAt', x."decided_at", 'createdAt', x."created_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_candidates" y
    where y."tenant_id" = list_duplicate_candidates.tenant
      and (list_duplicate_candidates.subject_type is null or y."subject_type" = list_duplicate_candidates.subject_type)
      and y."status" = coalesce(list_duplicate_candidates.status, 'open')
      and (v_after_at is null or (y."created_at", y."id") < (v_after_at, v_after_id))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true))
    order by y."created_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'createdAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) to authenticated, service_role;

-- Marks an open candidate as not a duplicate. A later scan does not queue it again.
create or replace function "better_supabase"."dismiss_duplicate"(candidate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = dismiss_duplicate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.manage'), false)) then
    raise exception 'not allowed to dismiss duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  update "better_supabase"."duplicate_candidates" x set "status" = 'rejected', "decided_by" = auth.uid(), "decided_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event('duplicate_candidate.rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."record_a", 'candidateId', v_row."id", 'otherId', v_row."record_b"), 'duplicate-candidates/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/duplicates');
  perform better_supabase.audit_event(
    event_type => 'duplicate_candidate.rejected',
    category => 'data',
    target_type => 'duplicate_candidate',
    record_id => v_row."id"::text,
    summary => 'dismissed the duplicate candidate ' || v_row."record_a" || ' and ' || v_row."record_b",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."record_a", 'candidateId', v_row."id", 'otherId', v_row."record_b")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'recordA', v_row."record_a", 'recordB', v_row."record_b", 'reasons', to_jsonb(v_row."reasons"), 'status', v_row."status", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."dismiss_duplicate"(uuid) from public, anon;
grant execute on function "better_supabase"."dismiss_duplicate"(uuid) to authenticated, service_role;

-- Folds record drop into record keep in one transaction: fill columns, the
-- declared references and every installed module's rows (comments, attachments,
-- tags and the rest) move to keep, the merge is recorded with a snapshot of drop,
-- and drop is deleted unless the type sets drop to keep.
create or replace function "better_supabase"."merge_duplicates"(tenant uuid, subject_type text, keep text, drop text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_snapshot jsonb;
  v_merge "better_supabase"."duplicate_merges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if merge_duplicates.subject_type is null or merge_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'duplicates.merge'), false)) then
    raise exception 'not allowed to merge records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if merge_duplicates.keep = merge_duplicates.drop then
    raise exception 'keep and drop must be different records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
      and x."merged_id" in (merge_duplicates.keep, merge_duplicates.drop)
  ) then
    raise exception 'one of the records was already merged into another' using errcode = 'PT409', hint = 'DUPLICATE_ALREADY_MERGED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true)) then
    raise exception 'not allowed to merge these records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_duplicate_merge_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop;
    end if;
  end;
  insert into "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id", "merged_id", "snapshot")
  values (merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop, v_snapshot)
  returning * into v_merge;
  update "better_supabase"."duplicate_candidates" x set "status" = 'merged', "decided_by" = auth.uid(), "decided_at" = now()
  where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
    and x."record_a" = least(merge_duplicates.keep, merge_duplicates.drop)
    and x."record_b" = greatest(merge_duplicates.keep, merge_duplicates.drop)
    and x."status" in ('open', 'stale');
  perform "better_supabase".emit_event('duplicate_merge.created', jsonb_build_object('organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'subjectId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'mergeId', v_merge."id"), 'duplicate-merges/' || v_merge."id"::text, (v_merge."tenant_id")::text, null, 'better-supabase/duplicates');
  perform "better_supabase".emit_event('subject.merged', jsonb_build_object('organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'subjectId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'mergeId', v_merge."id"), 'duplicate-merges/' || v_merge."id"::text, (v_merge."tenant_id")::text, null, 'better-supabase/duplicates');
  perform better_supabase.audit_event(
    event_type => 'subject.merged',
    category => 'data',
    target_type => 'duplicate_merge',
    record_id => v_merge."id"::text,
    summary => 'merged ' || v_merge."subject_type" || ' ' || v_merge."merged_id" || ' into ' || v_merge."survivor_id",
    tenant => (v_merge."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'subjectId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'mergeId', v_merge."id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_duplicate_merge_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_merge."id";
    end if;
  end;
  return jsonb_build_object('id', v_merge."id", 'organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'survivorId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'snapshot', v_merge."snapshot", 'mergedBy', v_merge."merged_by", 'mergedAt', v_merge."merged_at");
end;
$$;
revoke execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) to authenticated, service_role;

-- Merges an open candidate: keep is one of its two records, the other is
-- folded into it.
create or replace function "better_supabase"."merge_duplicate_candidate"(candidate_id uuid, keep text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = merge_duplicate_candidate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  if merge_duplicate_candidate.keep not in (v_row."record_a", v_row."record_b") then
    raise exception 'keep must be one of the candidate''s two records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  return "better_supabase"."merge_duplicates"(
    v_row."tenant_id", v_row."subject_type", merge_duplicate_candidate.keep,
    case when merge_duplicate_candidate.keep = v_row."record_a" then v_row."record_b" else v_row."record_a" end
  );
end;
$$;
revoke execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) to authenticated, service_role;

-- Follows a merged id to the record that survived, through any number of
-- merges. An id that was never merged answers as itself.
create or replace function "better_supabase"."resolve_merged_record"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := resolve_merged_record.subject_id;
  v_next text;
  v_hops integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_merged_record.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  loop
    select x."survivor_id" into v_next from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = resolve_merged_record.tenant
      and x."subject_type" = resolve_merged_record.subject_type and x."merged_id" = v_id;
    exit when v_next is null or v_hops >= 20;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return jsonb_build_object('subjectType', resolve_merged_record.subject_type, 'subjectId', v_id, 'merged', v_hops > 0, 'requestedId', resolve_merged_record.subject_id);
end;
$$;
revoke execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) to authenticated, service_role;

-- The merges of an organization, newest first, a page at a time. The snapshot
-- of the merged record shows only to a caller who may merge. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_merges"(tenant uuid, subject_type text default null, page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_may boolean;
  v_size integer := least(greatest(coalesce(list_duplicate_merges.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_merges.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_merges.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_merges.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_merges' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  v_may := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.merge'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'survivorId', x."survivor_id", 'mergedId', x."merged_id", 'snapshot', case when v_may then x."snapshot" end, 'mergedBy', x."merged_by", 'mergedAt', x."merged_at") order by x."merged_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_merges" y
    where y."tenant_id" = list_duplicate_merges.tenant
      and (list_duplicate_merges.subject_type is null or y."subject_type" = list_duplicate_merges.subject_type)
      and (v_after_at is null or (y."merged_at", y."id") < (v_after_at, v_after_id))
    order by y."merged_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'mergedAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."duplicate_candidates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."duplicate_candidates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."duplicate_candidates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."duplicate_candidates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What duplicates declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_duplicates"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"duplicates","level":3,"operations":{"read":"duplicates.read","manage":"duplicates.manage","merge":"duplicates.merge"},"tables":[
  {"name":"better_supabase.duplicate_candidates","table":"\"better_supabase\".\"duplicate_candidates\"","tenant":"tenant_id"},
  {"name":"better_supabase.duplicate_merges","table":"\"better_supabase\".\"duplicate_merges\"","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_duplicates"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_duplicates"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.duplicate_candidates deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"duplicate_candidate","event_prefix":"duplicate_candidate"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.duplicate_merges deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"duplicate_merge","event_prefix":"duplicate_merge"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block-data duplicates
-- @bsb-hash sha256:8986176901345b4f8a47c86c1f03274c444e5bfa05d9d2b4824e3f59ed8d1994
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('duplicates', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block duplicates@1 managed
-- @bsb-hash sha256:b8a46fddfbf8f578df2dfde6d53385bff52f9a4557f8e61e663ebd398348803c
-- Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Duplicates: matching rules per record type, a queue of candidate pairs, and a
-- merge that moves every reference to the survivor in one transaction.

-- Two records of one type that look like the same thing, found by scan_duplicates.
-- record_a sorts before record_b. reasons holds the match keys that agree.
create table "app_private"."duplicate_candidates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "record_a" text not null,
  "record_b" text not null,
  "reasons" text[] not null,
  "status" text not null default 'open' constraint bsb_duplicate_candidates_status_check check ("status" in ('open', 'rejected', 'merged', 'stale')),
  "decided_by" uuid,
  "decided_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_duplicate_candidates_check check ("record_a" < "record_b"),
  unique ("tenant_id", "subject_type", "record_a", "record_b")
);
create index "duplicate_candidates_status_idx" on "app_private"."duplicate_candidates" ("tenant_id", "subject_type", "status");
alter table "app_private"."duplicate_candidates" enable row level security;
revoke all on "app_private"."duplicate_candidates" from public, anon, authenticated;
grant select on "app_private"."duplicate_candidates" to authenticated;
grant all on "app_private"."duplicate_candidates" to service_role;
create policy bsb_duplicate_candidates_read on "app_private"."duplicate_candidates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))));

-- One row per merged record: the survivor it was folded into and the record as
-- it was. resolve_merged_record follows these rows. Only the functions read it,
-- because the snapshot holds the whole record.
create table "app_private"."duplicate_merges" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "survivor_id" text not null,
  "merged_id" text not null,
  "snapshot" jsonb not null,
  "merged_by" uuid default auth.uid(),
  "merged_at" timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "merged_id")
);
create index "duplicate_merges_survivor_idx" on "app_private"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id");
alter table "app_private"."duplicate_merges" enable row level security;
revoke all on "app_private"."duplicate_merges" from public, anon, authenticated;
grant all on "app_private"."duplicate_merges" to service_role;

-- Finds records of one type (all types when subject_type is null) that agree on
-- a match key and queues each pair once. A pair already decided stays decided.
-- max_pairs caps the pairs one key adds in one call (default 1000). Returns
-- how many candidates it added or widened.
create or replace function "app_private"."scan_duplicates"(tenant uuid, subject_type text default null, max_pairs integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type text;
  v_max integer := least(greatest(coalesce(scan_duplicates.max_pairs, 1000), 1), 10000);
  v_added integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', scan_duplicates.tenant, 'duplicates.manage'), false)) then
    raise exception 'not allowed to scan for duplicates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if scan_duplicates.subject_type is not null then
  if scan_duplicates.subject_type is null or scan_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  end if;
  for v_type in select t from unnest(array[]::text[]) t where scan_duplicates.subject_type is null or t = scan_duplicates.subject_type loop
  end loop;
  return jsonb_build_object('added', v_total);
end;
$$;
revoke execute on function "app_private"."scan_duplicates"(uuid, text, integer) from public, anon;
grant execute on function "app_private"."scan_duplicates"(uuid, text, integer) to authenticated, service_role;

-- The candidate pairs of an organization, newest first, where the caller can
-- read both records, a page at a time. status defaults to open. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "app_private"."list_duplicate_candidates"(tenant uuid, subject_type text default null, status text default 'open', page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_duplicate_candidates.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_candidates.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_candidates.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_candidates.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_candidates' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'recordA', x."record_a", 'recordB', x."record_b", 'reasons', to_jsonb(x."reasons"), 'status', x."status", 'decidedBy', x."decided_by", 'decidedAt', x."decided_at", 'createdAt', x."created_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "app_private"."duplicate_candidates" y
    where y."tenant_id" = list_duplicate_candidates.tenant
      and (list_duplicate_candidates.subject_type is null or y."subject_type" = list_duplicate_candidates.subject_type)
      and y."status" = coalesce(list_duplicate_candidates.status, 'open')
      and (v_after_at is null or (y."created_at", y."id") < (v_after_at, v_after_id))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true))
    order by y."created_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'createdAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "app_private"."list_duplicate_candidates"(uuid, text, text, integer, text) from public, anon;
grant execute on function "app_private"."list_duplicate_candidates"(uuid, text, text, integer, text) to authenticated, service_role;

-- Marks an open candidate as not a duplicate. A later scan does not queue it again.
create or replace function "app_private"."dismiss_duplicate"(candidate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."duplicate_candidates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."duplicate_candidates" x where x."id" = dismiss_duplicate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.manage'), false)) then
    raise exception 'not allowed to dismiss duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  update "app_private"."duplicate_candidates" x set "status" = 'rejected', "decided_by" = auth.uid(), "decided_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'recordA', v_row."record_a", 'recordB', v_row."record_b", 'reasons', to_jsonb(v_row."reasons"), 'status', v_row."status", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."dismiss_duplicate"(uuid) from public, anon;
grant execute on function "app_private"."dismiss_duplicate"(uuid) to authenticated, service_role;

-- Folds record drop into record keep in one transaction: fill columns, the
-- declared references and every installed module's rows (comments, attachments,
-- tags and the rest) move to keep, the merge is recorded with a snapshot of drop,
-- and drop is deleted unless the type sets drop to keep.
create or replace function "app_private"."merge_duplicates"(tenant uuid, subject_type text, keep text, drop text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_snapshot jsonb;
  v_merge "app_private"."duplicate_merges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if merge_duplicates.subject_type is null or merge_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'duplicates.merge'), false)) then
    raise exception 'not allowed to merge records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if merge_duplicates.keep = merge_duplicates.drop then
    raise exception 'keep and drop must be different records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  if exists (
    select 1 from "app_private"."duplicate_merges" x
    where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
      and x."merged_id" in (merge_duplicates.keep, merge_duplicates.drop)
  ) then
    raise exception 'one of the records was already merged into another' using errcode = 'PT409', hint = 'DUPLICATE_ALREADY_MERGED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true)) then
    raise exception 'not allowed to merge these records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_duplicate_merge_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop;
    end if;
  end;
  insert into "app_private"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id", "merged_id", "snapshot")
  values (merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop, v_snapshot)
  returning * into v_merge;
  update "app_private"."duplicate_candidates" x set "status" = 'merged', "decided_by" = auth.uid(), "decided_at" = now()
  where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
    and x."record_a" = least(merge_duplicates.keep, merge_duplicates.drop)
    and x."record_b" = greatest(merge_duplicates.keep, merge_duplicates.drop)
    and x."status" in ('open', 'stale');
  null;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_duplicate_merge_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_merge."id";
    end if;
  end;
  return jsonb_build_object('id', v_merge."id", 'organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'survivorId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'snapshot', v_merge."snapshot", 'mergedBy', v_merge."merged_by", 'mergedAt', v_merge."merged_at");
end;
$$;
revoke execute on function "app_private"."merge_duplicates"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."merge_duplicates"(uuid, text, text, text) to authenticated, service_role;

-- Merges an open candidate: keep is one of its two records, the other is
-- folded into it.
create or replace function "app_private"."merge_duplicate_candidate"(candidate_id uuid, keep text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."duplicate_candidates"%rowtype;
begin
  select * into v_row from "app_private"."duplicate_candidates" x where x."id" = merge_duplicate_candidate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  if merge_duplicate_candidate.keep not in (v_row."record_a", v_row."record_b") then
    raise exception 'keep must be one of the candidate''s two records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  return "app_private"."merge_duplicates"(
    v_row."tenant_id", v_row."subject_type", merge_duplicate_candidate.keep,
    case when merge_duplicate_candidate.keep = v_row."record_a" then v_row."record_b" else v_row."record_a" end
  );
end;
$$;
revoke execute on function "app_private"."merge_duplicate_candidate"(uuid, text) from public, anon;
grant execute on function "app_private"."merge_duplicate_candidate"(uuid, text) to authenticated, service_role;

-- Follows a merged id to the record that survived, through any number of
-- merges. An id that was never merged answers as itself.
create or replace function "app_private"."resolve_merged_record"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := resolve_merged_record.subject_id;
  v_next text;
  v_hops integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_merged_record.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  loop
    select x."survivor_id" into v_next from "app_private"."duplicate_merges" x
    where x."tenant_id" = resolve_merged_record.tenant
      and x."subject_type" = resolve_merged_record.subject_type and x."merged_id" = v_id;
    exit when v_next is null or v_hops >= 20;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return jsonb_build_object('subjectType', resolve_merged_record.subject_type, 'subjectId', v_id, 'merged', v_hops > 0, 'requestedId', resolve_merged_record.subject_id);
end;
$$;
revoke execute on function "app_private"."resolve_merged_record"(uuid, text, text) from public, anon;
grant execute on function "app_private"."resolve_merged_record"(uuid, text, text) to authenticated, service_role;

-- The merges of an organization, newest first, a page at a time. The snapshot
-- of the merged record shows only to a caller who may merge. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "app_private"."list_duplicate_merges"(tenant uuid, subject_type text default null, page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_may boolean;
  v_size integer := least(greatest(coalesce(list_duplicate_merges.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_merges.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_merges.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_merges.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_merges' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  v_may := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.merge'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'survivorId', x."survivor_id", 'mergedId', x."merged_id", 'snapshot', case when v_may then x."snapshot" end, 'mergedBy', x."merged_by", 'mergedAt', x."merged_at") order by x."merged_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "app_private"."duplicate_merges" y
    where y."tenant_id" = list_duplicate_merges.tenant
      and (list_duplicate_merges.subject_type is null or y."subject_type" = list_duplicate_merges.subject_type)
      and (v_after_at is null or (y."merged_at", y."id") < (v_after_at, v_after_id))
    order by y."merged_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'mergedAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "app_private"."list_duplicate_merges"(uuid, text, integer, text) from public, anon;
grant execute on function "app_private"."list_duplicate_merges"(uuid, text, integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."duplicate_candidates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."duplicate_candidates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."duplicate_candidates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."duplicate_candidates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What duplicates declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_duplicates"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"duplicates","level":3,"operations":{"read":"duplicates.read","manage":"duplicates.manage","merge":"duplicates.merge"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_duplicates"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_duplicates"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block-data duplicates
-- @bsb-hash sha256:8986176901345b4f8a47c86c1f03274c444e5bfa05d9d2b4824e3f59ed8d1994
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('duplicates', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block duplicates@1 managed
-- @bsb-hash sha256:29846b6856d2048eab6e2201055923e1454a9af045440a8cb0e936b34686f79d
-- Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Duplicates: matching rules per record type, a queue of candidate pairs, and a
-- merge that moves every reference to the survivor in one transaction.

-- Two records of one type that look like the same thing, found by scan_duplicates.
-- record_a sorts before record_b. reasons holds the match keys that agree.
create table "better_supabase"."duplicate_candidates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "record_a" text not null,
  "record_b" text not null,
  "reasons" text[] not null,
  "status" text not null default 'open' constraint bsb_duplicate_candidates_status_check check ("status" in ('open', 'rejected', 'merged', 'stale')),
  "decided_by" uuid,
  "decided_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_duplicate_candidates_check check ("record_a" < "record_b"),
  unique ("tenant_id", "subject_type", "record_a", "record_b")
);
create index "duplicate_candidates_status_idx" on "better_supabase"."duplicate_candidates" ("tenant_id", "subject_type", "status");
alter table "better_supabase"."duplicate_candidates" enable row level security;
revoke all on "better_supabase"."duplicate_candidates" from public, anon, authenticated;
grant select on "better_supabase"."duplicate_candidates" to authenticated;
grant all on "better_supabase"."duplicate_candidates" to service_role;
create policy bsb_duplicate_candidates_read on "better_supabase"."duplicate_candidates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))));

-- One row per merged record: the survivor it was folded into and the record as
-- it was. resolve_merged_record follows these rows. Only the functions read it,
-- because the snapshot holds the whole record.
create table "better_supabase"."duplicate_merges" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "survivor_id" text not null,
  "merged_id" text not null,
  "snapshot" jsonb not null,
  "merged_by" uuid default auth.uid(),
  "merged_at" timestamptz not null default now(),
  unique ("tenant_id", "subject_type", "merged_id")
);
create index "duplicate_merges_survivor_idx" on "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id");
alter table "better_supabase"."duplicate_merges" enable row level security;
revoke all on "better_supabase"."duplicate_merges" from public, anon, authenticated;
grant all on "better_supabase"."duplicate_merges" to service_role;

-- Finds records of one type (all types when subject_type is null) that agree on
-- a match key and queues each pair once. A pair already decided stays decided.
-- max_pairs caps the pairs one key adds in one call (default 1000). Returns
-- how many candidates it added or widened.
create or replace function "better_supabase"."scan_duplicates"(tenant uuid, subject_type text default null, max_pairs integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type text;
  v_max integer := least(greatest(coalesce(scan_duplicates.max_pairs, 1000), 1), 10000);
  v_added integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', scan_duplicates.tenant, 'duplicates.manage'), false)) then
    raise exception 'not allowed to scan for duplicates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if scan_duplicates.subject_type is not null then
  if scan_duplicates.subject_type is null or scan_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  end if;
  for v_type in select t from unnest(array[]::text[]) t where scan_duplicates.subject_type is null or t = scan_duplicates.subject_type loop
  end loop;
  return jsonb_build_object('added', v_total);
end;
$$;
revoke execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) from public, anon;
grant execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) to authenticated, service_role;

-- The candidate pairs of an organization, newest first, where the caller can
-- read both records, a page at a time. status defaults to open. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_candidates"(tenant uuid, subject_type text default null, status text default 'open', page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_duplicate_candidates.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_candidates.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_candidates.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_candidates.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_candidates' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'recordA', x."record_a", 'recordB', x."record_b", 'reasons', to_jsonb(x."reasons"), 'status', x."status", 'decidedBy', x."decided_by", 'decidedAt', x."decided_at", 'createdAt', x."created_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_candidates" y
    where y."tenant_id" = list_duplicate_candidates.tenant
      and (list_duplicate_candidates.subject_type is null or y."subject_type" = list_duplicate_candidates.subject_type)
      and y."status" = coalesce(list_duplicate_candidates.status, 'open')
      and (v_after_at is null or (y."created_at", y."id") < (v_after_at, v_after_id))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true))
    order by y."created_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'createdAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) to authenticated, service_role;

-- Marks an open candidate as not a duplicate. A later scan does not queue it again.
create or replace function "better_supabase"."dismiss_duplicate"(candidate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = dismiss_duplicate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.manage'), false)) then
    raise exception 'not allowed to dismiss duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  update "better_supabase"."duplicate_candidates" x set "status" = 'rejected', "decided_by" = auth.uid(), "decided_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'recordA', v_row."record_a", 'recordB', v_row."record_b", 'reasons', to_jsonb(v_row."reasons"), 'status', v_row."status", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."dismiss_duplicate"(uuid) from public, anon;
grant execute on function "better_supabase"."dismiss_duplicate"(uuid) to authenticated, service_role;

-- Folds record drop into record keep in one transaction: fill columns, the
-- declared references and every installed module's rows (comments, attachments,
-- tags and the rest) move to keep, the merge is recorded with a snapshot of drop,
-- and drop is deleted unless the type sets drop to keep.
create or replace function "better_supabase"."merge_duplicates"(tenant uuid, subject_type text, keep text, drop text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_snapshot jsonb;
  v_merge "better_supabase"."duplicate_merges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if merge_duplicates.subject_type is null or merge_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'duplicates.merge'), false)) then
    raise exception 'not allowed to merge records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if merge_duplicates.keep = merge_duplicates.drop then
    raise exception 'keep and drop must be different records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
      and x."merged_id" in (merge_duplicates.keep, merge_duplicates.drop)
  ) then
    raise exception 'one of the records was already merged into another' using errcode = 'PT409', hint = 'DUPLICATE_ALREADY_MERGED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true)) then
    raise exception 'not allowed to merge these records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_duplicate_merge_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop;
    end if;
  end;
  insert into "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id", "merged_id", "snapshot")
  values (merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop, v_snapshot)
  returning * into v_merge;
  update "better_supabase"."duplicate_candidates" x set "status" = 'merged', "decided_by" = auth.uid(), "decided_at" = now()
  where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
    and x."record_a" = least(merge_duplicates.keep, merge_duplicates.drop)
    and x."record_b" = greatest(merge_duplicates.keep, merge_duplicates.drop)
    and x."status" in ('open', 'stale');
  null;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_duplicate_merge_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_merge."id";
    end if;
  end;
  return jsonb_build_object('id', v_merge."id", 'organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'survivorId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'snapshot', v_merge."snapshot", 'mergedBy', v_merge."merged_by", 'mergedAt', v_merge."merged_at");
end;
$$;
revoke execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) to authenticated, service_role;

-- Merges an open candidate: keep is one of its two records, the other is
-- folded into it.
create or replace function "better_supabase"."merge_duplicate_candidate"(candidate_id uuid, keep text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = merge_duplicate_candidate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  if merge_duplicate_candidate.keep not in (v_row."record_a", v_row."record_b") then
    raise exception 'keep must be one of the candidate''s two records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  return "better_supabase"."merge_duplicates"(
    v_row."tenant_id", v_row."subject_type", merge_duplicate_candidate.keep,
    case when merge_duplicate_candidate.keep = v_row."record_a" then v_row."record_b" else v_row."record_a" end
  );
end;
$$;
revoke execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) to authenticated, service_role;

-- Follows a merged id to the record that survived, through any number of
-- merges. An id that was never merged answers as itself.
create or replace function "better_supabase"."resolve_merged_record"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := resolve_merged_record.subject_id;
  v_next text;
  v_hops integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_merged_record.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  loop
    select x."survivor_id" into v_next from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = resolve_merged_record.tenant
      and x."subject_type" = resolve_merged_record.subject_type and x."merged_id" = v_id;
    exit when v_next is null or v_hops >= 20;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return jsonb_build_object('subjectType', resolve_merged_record.subject_type, 'subjectId', v_id, 'merged', v_hops > 0, 'requestedId', resolve_merged_record.subject_id);
end;
$$;
revoke execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) to authenticated, service_role;

-- The merges of an organization, newest first, a page at a time. The snapshot
-- of the merged record shows only to a caller who may merge. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_merges"(tenant uuid, subject_type text default null, page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_may boolean;
  v_size integer := least(greatest(coalesce(list_duplicate_merges.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_merges.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_merges.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_merges.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_merges' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  v_may := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.merge'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'survivorId', x."survivor_id", 'mergedId', x."merged_id", 'snapshot', case when v_may then x."snapshot" end, 'mergedBy', x."merged_by", 'mergedAt', x."merged_at") order by x."merged_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_merges" y
    where y."tenant_id" = list_duplicate_merges.tenant
      and (list_duplicate_merges.subject_type is null or y."subject_type" = list_duplicate_merges.subject_type)
      and (v_after_at is null or (y."merged_at", y."id") < (v_after_at, v_after_id))
    order by y."merged_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'mergedAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."duplicate_candidates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."duplicate_candidates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."duplicate_candidates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."duplicate_candidates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What duplicates declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_duplicates"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"duplicates","level":3,"operations":{"read":"duplicates.read","manage":"duplicates.manage","merge":"duplicates.merge"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_duplicates"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_duplicates"() to service_role;

-- blocks.duplicates.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."scan_duplicates"(tenant uuid, subject_type text default null, max_pairs integer default 1000)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."scan_duplicates"($1, $2, $3) $$;
revoke execute on function "api"."scan_duplicates"(uuid, text, integer) from public, anon;
grant execute on function "api"."scan_duplicates"(uuid, text, integer) to authenticated, service_role;

create or replace function "api"."list_duplicate_candidates"(tenant uuid, subject_type text default null, status text default 'open', page_size integer default 50, cursor text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_duplicate_candidates"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_duplicate_candidates"(uuid, text, text, integer, text) from public, anon;
grant execute on function "api"."list_duplicate_candidates"(uuid, text, text, integer, text) to authenticated, service_role;

create or replace function "api"."dismiss_duplicate"(candidate_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."dismiss_duplicate"($1) $$;
revoke execute on function "api"."dismiss_duplicate"(uuid) from public, anon;
grant execute on function "api"."dismiss_duplicate"(uuid) to authenticated, service_role;

create or replace function "api"."merge_duplicates"(tenant uuid, subject_type text, keep text, drop text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."merge_duplicates"($1, $2, $3, $4) $$;
revoke execute on function "api"."merge_duplicates"(uuid, text, text, text) from public, anon;
grant execute on function "api"."merge_duplicates"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."merge_duplicate_candidate"(candidate_id uuid, keep text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."merge_duplicate_candidate"($1, $2) $$;
revoke execute on function "api"."merge_duplicate_candidate"(uuid, text) from public, anon;
grant execute on function "api"."merge_duplicate_candidate"(uuid, text) to authenticated, service_role;

create or replace function "api"."resolve_merged_record"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."resolve_merged_record"($1, $2, $3) $$;
revoke execute on function "api"."resolve_merged_record"(uuid, text, text) from public, anon;
grant execute on function "api"."resolve_merged_record"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."list_duplicate_merges"(tenant uuid, subject_type text default null, page_size integer default 50, cursor text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_duplicate_merges"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_duplicate_merges"(uuid, text, integer, text) from public, anon;
grant execute on function "api"."list_duplicate_merges"(uuid, text, integer, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block-data duplicates
-- @bsb-hash sha256:8986176901345b4f8a47c86c1f03274c444e5bfa05d9d2b4824e3f59ed8d1994
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('duplicates', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block duplicates@1 managed
-- @bsb-hash sha256:bd19baccf2c2c5d815fdb9812980d2641f9758660c26e11ae427240e62b31f3a
-- Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Duplicates: matching rules per record type, a queue of candidate pairs, and a
-- merge that moves every reference to the survivor in one transaction.

-- Two records of one type that look like the same thing, found by scan_duplicates.
-- record_a sorts before record_b. reasons holds the match keys that agree.
-- better_supabase.duplicate_candidates is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."duplicate_candidates" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."duplicate_candidates" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."duplicate_candidates" add column if not exists "subject_type" text;
alter table "better_supabase"."duplicate_candidates" add column if not exists "record_a" text;
alter table "better_supabase"."duplicate_candidates" add column if not exists "record_b" text;
alter table "better_supabase"."duplicate_candidates" add column if not exists "reasons" text[];
alter table "better_supabase"."duplicate_candidates" add column if not exists "status" text not null default 'open' constraint bsb_duplicate_candidates_status_check check ("status" in ('open', 'rejected', 'merged', 'stale'));
alter table "better_supabase"."duplicate_candidates" add column if not exists "decided_by" uuid;
alter table "better_supabase"."duplicate_candidates" add column if not exists "decided_at" timestamptz;
alter table "better_supabase"."duplicate_candidates" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "duplicate_candidates_id_idx" on "better_supabase"."duplicate_candidates" ("id");
create unique index if not exists "bsb_duplicate_candidates_pair_key" on "better_supabase"."duplicate_candidates" ("tenant_id", "subject_type", "record_a", "record_b");
create index if not exists "duplicate_candidates_status_idx" on "better_supabase"."duplicate_candidates" ("tenant_id", "subject_type", "status");
alter table "better_supabase"."duplicate_candidates" enable row level security;
grant select on "better_supabase"."duplicate_candidates" to authenticated;
grant all on "better_supabase"."duplicate_candidates" to service_role;
create policy bsb_duplicate_candidates_read on "better_supabase"."duplicate_candidates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))));

-- One row per merged record: the survivor it was folded into and the record as
-- it was. resolve_merged_record follows these rows. Only the functions read it,
-- because the snapshot holds the whole record.
-- better_supabase.duplicate_merges is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."duplicate_merges" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."duplicate_merges" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."duplicate_merges" add column if not exists "subject_type" text;
alter table "better_supabase"."duplicate_merges" add column if not exists "survivor_id" text;
alter table "better_supabase"."duplicate_merges" add column if not exists "merged_id" text;
alter table "better_supabase"."duplicate_merges" add column if not exists "snapshot" jsonb;
alter table "better_supabase"."duplicate_merges" add column if not exists "merged_by" uuid default auth.uid();
alter table "better_supabase"."duplicate_merges" add column if not exists "merged_at" timestamptz not null default now();
create index if not exists "duplicate_merges_id_idx" on "better_supabase"."duplicate_merges" ("id");
create unique index if not exists "bsb_duplicate_merges_merged_key" on "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "merged_id");
create index if not exists "duplicate_merges_survivor_idx" on "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id");
alter table "better_supabase"."duplicate_merges" enable row level security;
grant all on "better_supabase"."duplicate_merges" to service_role;

-- Finds records of one type (all types when subject_type is null) that agree on
-- a match key and queues each pair once. A pair already decided stays decided.
-- max_pairs caps the pairs one key adds in one call (default 1000). Returns
-- how many candidates it added or widened.
create or replace function "better_supabase"."scan_duplicates"(tenant uuid, subject_type text default null, max_pairs integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type text;
  v_max integer := least(greatest(coalesce(scan_duplicates.max_pairs, 1000), 1), 10000);
  v_added integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', scan_duplicates.tenant, 'duplicates.manage'), false)) then
    raise exception 'not allowed to scan for duplicates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if scan_duplicates.subject_type is not null then
  if scan_duplicates.subject_type is null or scan_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  end if;
  for v_type in select t from unnest(array[]::text[]) t where scan_duplicates.subject_type is null or t = scan_duplicates.subject_type loop
  end loop;
  return jsonb_build_object('added', v_total);
end;
$$;
revoke execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) from public, anon;
grant execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) to authenticated, service_role;

-- The candidate pairs of an organization, newest first, where the caller can
-- read both records, a page at a time. status defaults to open. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_candidates"(tenant uuid, subject_type text default null, status text default 'open', page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_duplicate_candidates.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_candidates.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_candidates.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_candidates.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_candidates' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'recordA', x."record_a", 'recordB', x."record_b", 'reasons', to_jsonb(x."reasons"), 'status', x."status", 'decidedBy', x."decided_by", 'decidedAt', x."decided_at", 'createdAt', x."created_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_candidates" y
    where y."tenant_id" = list_duplicate_candidates.tenant
      and (list_duplicate_candidates.subject_type is null or y."subject_type" = list_duplicate_candidates.subject_type)
      and y."status" = coalesce(list_duplicate_candidates.status, 'open')
      and (v_after_at is null or (y."created_at", y."id") < (v_after_at, v_after_id))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true))
    order by y."created_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'createdAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) to authenticated, service_role;

-- Marks an open candidate as not a duplicate. A later scan does not queue it again.
create or replace function "better_supabase"."dismiss_duplicate"(candidate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = dismiss_duplicate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.manage'), false)) then
    raise exception 'not allowed to dismiss duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  update "better_supabase"."duplicate_candidates" x set "status" = 'rejected', "decided_by" = auth.uid(), "decided_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'recordA', v_row."record_a", 'recordB', v_row."record_b", 'reasons', to_jsonb(v_row."reasons"), 'status', v_row."status", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."dismiss_duplicate"(uuid) from public, anon;
grant execute on function "better_supabase"."dismiss_duplicate"(uuid) to authenticated, service_role;

-- Folds record drop into record keep in one transaction: fill columns, the
-- declared references and every installed module's rows (comments, attachments,
-- tags and the rest) move to keep, the merge is recorded with a snapshot of drop,
-- and drop is deleted unless the type sets drop to keep.
create or replace function "better_supabase"."merge_duplicates"(tenant uuid, subject_type text, keep text, drop text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_snapshot jsonb;
  v_merge "better_supabase"."duplicate_merges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if merge_duplicates.subject_type is null or merge_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'duplicates.merge'), false)) then
    raise exception 'not allowed to merge records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if merge_duplicates.keep = merge_duplicates.drop then
    raise exception 'keep and drop must be different records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
      and x."merged_id" in (merge_duplicates.keep, merge_duplicates.drop)
  ) then
    raise exception 'one of the records was already merged into another' using errcode = 'PT409', hint = 'DUPLICATE_ALREADY_MERGED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true)) then
    raise exception 'not allowed to merge these records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_duplicate_merge_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop;
    end if;
  end;
  insert into "better_supabase"."duplicate_merges" ("tenant_id", "subject_type", "survivor_id", "merged_id", "snapshot")
  values (merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop, v_snapshot)
  returning * into v_merge;
  update "better_supabase"."duplicate_candidates" x set "status" = 'merged', "decided_by" = auth.uid(), "decided_at" = now()
  where x."tenant_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
    and x."record_a" = least(merge_duplicates.keep, merge_duplicates.drop)
    and x."record_b" = greatest(merge_duplicates.keep, merge_duplicates.drop)
    and x."status" in ('open', 'stale');
  null;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_duplicate_merge_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_merge."id";
    end if;
  end;
  return jsonb_build_object('id', v_merge."id", 'organizationId', v_merge."tenant_id", 'subjectType', v_merge."subject_type", 'survivorId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'snapshot', v_merge."snapshot", 'mergedBy', v_merge."merged_by", 'mergedAt', v_merge."merged_at");
end;
$$;
revoke execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) to authenticated, service_role;

-- Merges an open candidate: keep is one of its two records, the other is
-- folded into it.
create or replace function "better_supabase"."merge_duplicate_candidate"(candidate_id uuid, keep text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = merge_duplicate_candidate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  if merge_duplicate_candidate.keep not in (v_row."record_a", v_row."record_b") then
    raise exception 'keep must be one of the candidate''s two records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  return "better_supabase"."merge_duplicates"(
    v_row."tenant_id", v_row."subject_type", merge_duplicate_candidate.keep,
    case when merge_duplicate_candidate.keep = v_row."record_a" then v_row."record_b" else v_row."record_a" end
  );
end;
$$;
revoke execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) to authenticated, service_role;

-- Follows a merged id to the record that survived, through any number of
-- merges. An id that was never merged answers as itself.
create or replace function "better_supabase"."resolve_merged_record"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := resolve_merged_record.subject_id;
  v_next text;
  v_hops integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_merged_record.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  loop
    select x."survivor_id" into v_next from "better_supabase"."duplicate_merges" x
    where x."tenant_id" = resolve_merged_record.tenant
      and x."subject_type" = resolve_merged_record.subject_type and x."merged_id" = v_id;
    exit when v_next is null or v_hops >= 20;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return jsonb_build_object('subjectType', resolve_merged_record.subject_type, 'subjectId', v_id, 'merged', v_hops > 0, 'requestedId', resolve_merged_record.subject_id);
end;
$$;
revoke execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) to authenticated, service_role;

-- The merges of an organization, newest first, a page at a time. The snapshot
-- of the merged record shows only to a caller who may merge. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_merges"(tenant uuid, subject_type text default null, page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_may boolean;
  v_size integer := least(greatest(coalesce(list_duplicate_merges.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_merges.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_merges.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_merges.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_merges' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  v_may := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.merge'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'survivorId', x."survivor_id", 'mergedId', x."merged_id", 'snapshot', case when v_may then x."snapshot" end, 'mergedBy', x."merged_by", 'mergedAt', x."merged_at") order by x."merged_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_merges" y
    where y."tenant_id" = list_duplicate_merges.tenant
      and (list_duplicate_merges.subject_type is null or y."subject_type" = list_duplicate_merges.subject_type)
      and (v_after_at is null or (y."merged_at", y."id") < (v_after_at, v_after_id))
    order by y."merged_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'mergedAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."duplicate_candidates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."duplicate_candidates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."duplicate_candidates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."duplicate_candidates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What duplicates declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_duplicates"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"duplicates","level":3,"operations":{"read":"duplicates.read","manage":"duplicates.manage","merge":"duplicates.merge"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_duplicates"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_duplicates"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block-data duplicates
-- @bsb-hash sha256:8986176901345b4f8a47c86c1f03274c444e5bfa05d9d2b4824e3f59ed8d1994
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('duplicates', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block duplicates@1 managed
-- @bsb-hash sha256:208a930091a29062309546f6b6bfbd25bad93cbb0002f548d2d80cc178c10f4b
-- Duplicate detection and merge across record types: matching rules per type on normalized email, phone, identifier and name, a queue of candidate pairs, and a merge that moves every reference to the survivor, keeps an audit record and leaves a redirect from the merged id.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Duplicates: matching rules per record type, a queue of candidate pairs, and a
-- merge that moves every reference to the survivor in one transaction.

-- Two records of one type that look like the same thing, found by scan_duplicates.
-- record_a sorts before record_b. reasons holds the match keys that agree.
create table "better_supabase"."duplicate_candidates" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "subject_type" text not null,
  "record_a" text not null,
  "record_b" text not null,
  "reasons" text[] not null,
  "status" text not null default 'open' constraint bsb_duplicate_candidates_status_check check ("status" in ('open', 'rejected', 'merged', 'stale')),
  "decided_by" uuid,
  "decided_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_duplicate_candidates_check check ("record_a" < "record_b"),
  unique ("org_id", "subject_type", "record_a", "record_b")
);
create index "duplicate_candidates_status_idx" on "better_supabase"."duplicate_candidates" ("org_id", "subject_type", "status");
alter table "better_supabase"."duplicate_candidates" enable row level security;
revoke all on "better_supabase"."duplicate_candidates" from public, anon, authenticated;
grant select on "better_supabase"."duplicate_candidates" to authenticated;
grant all on "better_supabase"."duplicate_candidates" to service_role;
create policy bsb_duplicate_candidates_read on "better_supabase"."duplicate_candidates"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))));

-- One row per merged record: the survivor it was folded into and the record as
-- it was. resolve_merged_record follows these rows. Only the functions read it,
-- because the snapshot holds the whole record.
create table "better_supabase"."duplicate_merges" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "subject_type" text not null,
  "survivor_id" text not null,
  "merged_id" text not null,
  "snapshot" jsonb not null,
  "merged_by" uuid default auth.uid(),
  "merged_at" timestamptz not null default now(),
  unique ("org_id", "subject_type", "merged_id")
);
create index "duplicate_merges_survivor_idx" on "better_supabase"."duplicate_merges" ("org_id", "subject_type", "survivor_id");
alter table "better_supabase"."duplicate_merges" enable row level security;
revoke all on "better_supabase"."duplicate_merges" from public, anon, authenticated;
grant all on "better_supabase"."duplicate_merges" to service_role;

-- Finds records of one type (all types when subject_type is null) that agree on
-- a match key and queues each pair once. A pair already decided stays decided.
-- max_pairs caps the pairs one key adds in one call (default 1000). Returns
-- how many candidates it added or widened.
create or replace function "better_supabase"."scan_duplicates"(tenant uuid, subject_type text default null, max_pairs integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type text;
  v_max integer := least(greatest(coalesce(scan_duplicates.max_pairs, 1000), 1), 10000);
  v_added integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', scan_duplicates.tenant, 'duplicates.manage'), false)) then
    raise exception 'not allowed to scan for duplicates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if scan_duplicates.subject_type is not null then
  if scan_duplicates.subject_type is null or scan_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  end if;
  for v_type in select t from unnest(array[]::text[]) t where scan_duplicates.subject_type is null or t = scan_duplicates.subject_type loop
  end loop;
  return jsonb_build_object('added', v_total);
end;
$$;
revoke execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) from public, anon;
grant execute on function "better_supabase"."scan_duplicates"(uuid, text, integer) to authenticated, service_role;

-- The candidate pairs of an organization, newest first, where the caller can
-- read both records, a page at a time. status defaults to open. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_candidates"(tenant uuid, subject_type text default null, status text default 'open', page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_duplicate_candidates.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_candidates.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_candidates.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_candidates.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_candidates.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_candidates' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'recordA', x."record_a", 'recordB', x."record_b", 'reasons', to_jsonb(x."reasons"), 'status', x."status", 'decidedBy', x."decided_by", 'decidedAt', x."decided_at", 'createdAt', x."created_at") order by x."created_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_candidates" y
    where y."org_id" = list_duplicate_candidates.tenant
      and (list_duplicate_candidates.subject_type is null or y."subject_type" = list_duplicate_candidates.subject_type)
      and y."status" = coalesce(list_duplicate_candidates.status, 'open')
      and (v_after_at is null or (y."created_at", y."id") < (v_after_at, v_after_id))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true))
    order by y."created_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'createdAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_candidates"(uuid, text, text, integer, text) to authenticated, service_role;

-- Marks an open candidate as not a duplicate. A later scan does not queue it again.
create or replace function "better_supabase"."dismiss_duplicate"(candidate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = dismiss_duplicate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'duplicates.manage'), false)) then
    raise exception 'not allowed to dismiss duplicate candidates' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  update "better_supabase"."duplicate_candidates" x set "status" = 'rejected', "decided_by" = auth.uid(), "decided_at" = now()
  where x."id" = v_row."id" returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'subjectType', v_row."subject_type", 'recordA', v_row."record_a", 'recordB', v_row."record_b", 'reasons', to_jsonb(v_row."reasons"), 'status', v_row."status", 'decidedBy', v_row."decided_by", 'decidedAt', v_row."decided_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."dismiss_duplicate"(uuid) from public, anon;
grant execute on function "better_supabase"."dismiss_duplicate"(uuid) to authenticated, service_role;

-- Folds record drop into record keep in one transaction: fill columns, the
-- declared references and every installed module's rows (comments, attachments,
-- tags and the rest) move to keep, the merge is recorded with a snapshot of drop,
-- and drop is deleted unless the type sets drop to keep.
create or replace function "better_supabase"."merge_duplicates"(tenant uuid, subject_type text, keep text, drop text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_snapshot jsonb;
  v_merge "better_supabase"."duplicate_merges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if merge_duplicates.subject_type is null or merge_duplicates.subject_type not in (null) then
    raise exception 'this record type isn''t set up for duplicate detection' using errcode = '22023', hint = 'DUPLICATE_SUBJECT_UNSUPPORTED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', merge_duplicates.tenant, 'duplicates.merge'), false)) then
    raise exception 'not allowed to merge records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if merge_duplicates.keep = merge_duplicates.drop then
    raise exception 'keep and drop must be different records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."duplicate_merges" x
    where x."org_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
      and x."merged_id" in (merge_duplicates.keep, merge_duplicates.drop)
  ) then
    raise exception 'one of the records was already merged into another' using errcode = 'PT409', hint = 'DUPLICATE_ALREADY_MERGED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (true and true)) then
    raise exception 'not allowed to merge these records' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_duplicate_merge_create"(uuid, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text)', v_hook::oid::regproc)
        using merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop;
    end if;
  end;
  insert into "better_supabase"."duplicate_merges" ("org_id", "subject_type", "survivor_id", "merged_id", "snapshot")
  values (merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop, v_snapshot)
  returning * into v_merge;
  update "better_supabase"."duplicate_candidates" x set "status" = 'merged', "decided_by" = auth.uid(), "decided_at" = now()
  where x."org_id" = merge_duplicates.tenant and x."subject_type" = merge_duplicates.subject_type
    and x."record_a" = least(merge_duplicates.keep, merge_duplicates.drop)
    and x."record_b" = greatest(merge_duplicates.keep, merge_duplicates.drop)
    and x."status" in ('open', 'stale');
  null;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_duplicate_merge_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_merge."id";
    end if;
  end;
  return jsonb_build_object('id', v_merge."id", 'organizationId', v_merge."org_id", 'subjectType', v_merge."subject_type", 'survivorId', v_merge."survivor_id", 'mergedId', v_merge."merged_id", 'snapshot', v_merge."snapshot", 'mergedBy', v_merge."merged_by", 'mergedAt', v_merge."merged_at");
end;
$$;
revoke execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicates"(uuid, text, text, text) to authenticated, service_role;

-- Merges an open candidate: keep is one of its two records, the other is
-- folded into it.
create or replace function "better_supabase"."merge_duplicate_candidate"(candidate_id uuid, keep text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."duplicate_candidates"%rowtype;
begin
  select * into v_row from "better_supabase"."duplicate_candidates" x where x."id" = merge_duplicate_candidate.candidate_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'duplicates.read'), false)) then
    raise exception 'duplicate candidate not found' using errcode = 'P0002', hint = 'DUPLICATE_CANDIDATE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    raise exception 'the candidate was already decided or is stale' using errcode = 'PT409', hint = 'DUPLICATE_CANDIDATE_CLOSED';
  end if;
  if merge_duplicate_candidate.keep not in (v_row."record_a", v_row."record_b") then
    raise exception 'keep must be one of the candidate''s two records' using errcode = '22023', hint = 'DUPLICATE_MERGE_INVALID';
  end if;
  return "better_supabase"."merge_duplicates"(
    v_row."org_id", v_row."subject_type", merge_duplicate_candidate.keep,
    case when merge_duplicate_candidate.keep = v_row."record_a" then v_row."record_b" else v_row."record_a" end
  );
end;
$$;
revoke execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) from public, anon;
grant execute on function "better_supabase"."merge_duplicate_candidate"(uuid, text) to authenticated, service_role;

-- Follows a merged id to the record that survived, through any number of
-- merges. An id that was never merged answers as itself.
create or replace function "better_supabase"."resolve_merged_record"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := resolve_merged_record.subject_id;
  v_next text;
  v_hops integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', resolve_merged_record.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  loop
    select x."survivor_id" into v_next from "better_supabase"."duplicate_merges" x
    where x."org_id" = resolve_merged_record.tenant
      and x."subject_type" = resolve_merged_record.subject_type and x."merged_id" = v_id;
    exit when v_next is null or v_hops >= 20;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return jsonb_build_object('subjectType', resolve_merged_record.subject_type, 'subjectId', v_id, 'merged', v_hops > 0, 'requestedId', resolve_merged_record.subject_id);
end;
$$;
revoke execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."resolve_merged_record"(uuid, text, text) to authenticated, service_role;

-- The merges of an organization, newest first, a page at a time. The snapshot
-- of the merged record shows only to a caller who may merge. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function "better_supabase"."list_duplicate_merges"(tenant uuid, subject_type text default null, page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_may boolean;
  v_size integer := least(greatest(coalesce(list_duplicate_merges.page_size, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.read'), false)) then
    raise exception 'not allowed to read merges' using errcode = '42501', hint = 'DUPLICATE_FORBIDDEN';
  end if;
  if nullif(list_duplicate_merges.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_merges.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_merges.cursor, '|', 2)::uuid;
    exception when others then
      raise exception 'cursor is not a nextCursor of list_duplicate_merges' using errcode = '22023', hint = 'DUPLICATE_CURSOR_INVALID';
    end;
  end if;
  v_may := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_duplicate_merges.tenant, 'duplicates.merge'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'survivorId', x."survivor_id", 'mergedId', x."merged_id", 'snapshot', case when v_may then x."snapshot" end, 'mergedBy', x."merged_by", 'mergedAt', x."merged_at") order by x."merged_at" desc, x."id" desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from "better_supabase"."duplicate_merges" y
    where y."org_id" = list_duplicate_merges.tenant
      and (list_duplicate_merges.subject_type is null or y."subject_type" = list_duplicate_merges.subject_type)
      and (v_after_at is null or (y."merged_at", y."id") < (v_after_at, v_after_id))
    order by y."merged_at" desc, y."id" desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'mergedAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
revoke execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) from public, anon;
grant execute on function "better_supabase"."list_duplicate_merges"(uuid, text, integer, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."duplicate_candidates" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('duplicates.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."duplicate_candidates" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."duplicate_candidates" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."duplicate_candidates" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- What duplicates declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_duplicates"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"duplicates","level":3,"operations":{"read":"duplicates.read","manage":"duplicates.manage","merge":"duplicates.merge"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_duplicates"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_duplicates"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_207_duplicates.sql
-- better-supabase module: duplicates
-- @bsb-block-data duplicates
-- @bsb-hash sha256:8986176901345b4f8a47c86c1f03274c444e5bfa05d9d2b4824e3f59ed8d1994
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('duplicates', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
