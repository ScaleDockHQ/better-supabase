-- ==== alone: schema supabase/schemas/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block collections@3 managed
-- @bsb-hash sha256:290cbc93a0880979848e59aa7c8f4af9f5799a079e81e6254b63c041c6fe2808
-- Favorites (a member's ranked stars on any registered record), lists (named, static collections of one subject type owned by a user, a team or the organization) and saved items (a member's records to come back to, with a note and a reminder), with entries hidden unless the caller can read their record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Favorites (a member's starred records, ranked for a sidebar), lists (named,
-- static collections of one subject type) and saved items (a member's records
-- to come back to, with a reminder) on config.recordTypes records.

create table "better_supabase"."subject_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "scope" text not null default 'user' constraint bsb_subject_collections_scope_check check ("scope" in ('user', 'team', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "name" text not null constraint bsb_subject_collections_name_check check (length("name") >= 1 and length("name") <= 120),
  "description" text constraint bsb_subject_collections_description_check check (length("description") <= 2000),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_subject_collections_check check ("scope" <> 'user' or "owner_id" is not null),
  constraint bsb_subject_collections_check1 check ("scope" <> 'team' or "team_id" is not null)
);
create index subject_collections_tenant_type_idx on "better_supabase"."subject_collections" ("tenant_id", "subject_type", lower("name"));
create index subject_collections_owner_idx on "better_supabase"."subject_collections" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."subject_collections" enable row level security;
revoke all on "better_supabase"."subject_collections" from public, anon, authenticated;
grant select on "better_supabase"."subject_collections" to authenticated;
grant all on "better_supabase"."subject_collections" to service_role;

create table "better_supabase"."subject_collection_entries" (
  "collection_id" uuid not null references "better_supabase"."subject_collections" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "added_by" uuid,
  "added_at" timestamptz not null default now(),
  primary key ("collection_id", "subject_id")
);
create index subject_collection_entries_rank_idx on "better_supabase"."subject_collection_entries" ("collection_id", "rank", "subject_id");
create index subject_collection_entries_subject_idx on "better_supabase"."subject_collection_entries" ("subject_type", "subject_id");
alter table "better_supabase"."subject_collection_entries" enable row level security;
revoke all on "better_supabase"."subject_collection_entries" from public, anon, authenticated;
grant select on "better_supabase"."subject_collection_entries" to authenticated;
grant all on "better_supabase"."subject_collection_entries" to service_role;

create table "better_supabase"."collection_favorites" (
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "created_at" timestamptz not null default now(),
  primary key ("user_id", "subject_type", "subject_id")
);
create index "collection_favorites_user_rank_idx" on "better_supabase"."collection_favorites" ("user_id", "tenant_id", "rank");
create index "collection_favorites_subject_idx" on "better_supabase"."collection_favorites" ("subject_type", "subject_id");
alter table "better_supabase"."collection_favorites" enable row level security;
revoke all on "better_supabase"."collection_favorites" from public, anon, authenticated;
grant select on "better_supabase"."collection_favorites" to authenticated;
grant all on "better_supabase"."collection_favorites" to service_role;

create table "better_supabase"."collection_star_folders" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_collection_star_folders_name_check check (length("name") >= 1 and length("name") <= 120),
  "rank" text collate "C" not null default 'V'
);
alter table "better_supabase"."collection_star_folders" enable row level security;
alter table "better_supabase"."collection_favorites" add column "folder_id" uuid references "better_supabase"."collection_star_folders" ("id") on delete set null;
create index "collection_star_folders_user_idx" on "better_supabase"."collection_star_folders" ("user_id");
create index "collection_favorites_folder_idx" on "better_supabase"."collection_favorites" ("folder_id") where "folder_id" is not null;

create or replace function "better_supabase"."save_star_folder"(tenant uuid, id uuid, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."collection_star_folders";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if save_star_folder.id is null then
    insert into "better_supabase"."collection_star_folders" ("user_id", "tenant_id", "name")
    values (auth.uid(), save_star_folder.tenant, save_star_folder.name)
    returning * into v_row;
  else
    update "better_supabase"."collection_star_folders" x
    set "name" = save_star_folder.name
    where x."id" = save_star_folder.id and x."user_id" = auth.uid()
    returning * into v_row;
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_star_folder"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_star_folders" x
  where x."id" = remove_star_folder.id and x."user_id" = auth.uid();
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."remove_star_folder"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_star_folder"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."move_star"(subject_type text, subject_id text, folder uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."collection_favorites" x
  set "folder_id" = move_star.folder
  where x."user_id" = auth.uid()
    and x."subject_type" = move_star.subject_type
    and x."subject_id" = move_star.subject_id;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."move_star"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."move_star"(text, text, uuid) to authenticated, service_role;


create table "better_supabase"."saved_items" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "note" text constraint bsb_saved_items_note_check check (length("note") <= 1000),
  "remind_at" timestamptz,
  "reminded_at" timestamptz,
  "completed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("user_id", "subject_type", "subject_id")
);
create index saved_items_user_idx on "better_supabase"."saved_items" ("user_id", "tenant_id", "created_at" desc, "id" desc);
create index saved_items_subject_idx on "better_supabase"."saved_items" ("subject_type", "subject_id");
create index saved_items_due_idx on "better_supabase"."saved_items" ("remind_at") where "reminded_at" is null and "completed_at" is null;
alter table "better_supabase"."saved_items" enable row level security;
revoke all on "better_supabase"."saved_items" from public, anon, authenticated;
grant select on "better_supabase"."saved_items" to authenticated;
grant all on "better_supabase"."saved_items" to service_role;

-- A collection is visible to its owner, its team's members or the whole
-- tenant. An entry is visible when its collection is and the caller can
-- read its record, so a shared list never shows a record to someone who
-- can't open it. Stars and saved items are the caller's own.
create policy bsb_subject_collections_read on "better_supabase"."subject_collections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))) and (
  ("scope" = 'user' and "owner_id" = (select auth.uid()))
  or ("scope" = 'team' and false)
  or "scope" = 'tenant'
));
create policy bsb_subject_collection_entries_read on "better_supabase"."subject_collection_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and exists (select 1 from "better_supabase"."subject_collections" c where c."id" = "collection_id")
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_collection_favorites_read on "better_supabase"."collection_favorites"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_saved_items_read on "better_supabase"."saved_items"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- A list of one subject type, owned by the caller (scope user), a team
-- they belong to, or the whole tenant. Shared scopes need collections.share.

create or replace function "better_supabase"."create_collection"(tenant uuid, subject_type text, name text, scope text, team text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_scope text := coalesce(create_collection.scope, 'user');
  v_name text := nullif(trim(create_collection.name), '');
  v_service boolean := auth.role() = 'service_role';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_scope not in ('user', 'team', 'tenant') then
    raise exception 'scope must be user, team or tenant' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if create_collection.subject_type is null or not (create_collection.subject_type = any ('{}'::text[])) then
    raise exception 'not a subject type in config.recordTypes' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_UNKNOWN';
  end if;
  if v_name is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  if not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.write'), false)) then
    raise exception 'not allowed to create collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'user' and auth.uid() is null then
    raise exception 'a personal collection needs a signed-in user' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_scope <> 'user' and not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.share'), false)) then
    raise exception 'not allowed to share collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'team' then
    if create_collection.team is null then
      raise exception 'a team collection needs a team' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    if not (v_service or false) then
      raise exception 'not a member of this team' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_create"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using create_collection.tenant, create_collection.subject_type, v_scope;
    end if;
  end;
  insert into "better_supabase"."subject_collections" ("tenant_id", "subject_type", "scope", "owner_id", "team_id", "name", "description", "created_by")
  values (create_collection.tenant, create_collection.subject_type, v_scope,
    case when v_scope = 'user' then auth.uid() end,
    case when v_scope = 'team' then create_collection.team end,
    v_name, nullif(trim(create_collection.description), ''), auth.uid())
  returning "id" into v_id;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_id);
end;
$$;
revoke execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) to authenticated, service_role;

-- A null name keeps it; an empty description clears it, a null one keeps it.

create or replace function "better_supabase"."rename_collection"(collection uuid, name text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rename_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if rename_collection.name is not null and nullif(trim(rename_collection.name), '') is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  update "better_supabase"."subject_collections" x set
    "name" = coalesce(trim(rename_collection.name), x."name"),
    "description" = case when rename_collection.description is null then x."description"
      else nullif(trim(rename_collection.description), '') end,
    "updated_at" = now()
  where x."id" = v_row."id";
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_row."id");
end;
$$;
revoke execute on function "better_supabase"."rename_collection"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rename_collection"(uuid, text, text) to authenticated, service_role;

-- Archives a collection (archived true) or restores it. An archived
-- collection keeps its entries but takes no changes to them.
create or replace function "better_supabase"."archive_collection"(collection uuid, archived boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = archive_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  update "better_supabase"."subject_collections" x set
    "archived_at" = case when coalesce(archive_collection.archived, true) then coalesce(x."archived_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id";
  if coalesce(archive_collection.archived, true) and v_row."archived_at" is null then
    null;
  elsif not coalesce(archive_collection.archived, true) and v_row."archived_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."archive_collection"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_collection"(uuid, boolean) to authenticated, service_role;

-- The collections the caller sees in a tenant, by name: every subject type
-- when subject_type is null, archived ones only with include_archived.
create or replace function "better_supabase"."list_collections"(tenant uuid, subject_type text, include_archived boolean)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  where x."tenant_id" = list_collections.tenant
    and (list_collections.subject_type is null or x."subject_type" = list_collections.subject_type)
    and (coalesce(list_collections.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_collections"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_collections"(uuid, text, boolean) to authenticated, service_role;

-- The collections the caller sees as a keyset page, by name (ADR 1077). filters
-- is { subjectType, scope (each a value or a list), includeArchived (true),
-- search, sort (name, createdAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. Row security decides what is visible.
create or replace function "better_supabase"."page_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_collections.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('subjectType', 'scope') then
      raise exception 'facet is one of subjectType, scope' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'subjectType' then (x."subject_type")::text when 'scope' then (x."scope"::text)::text end) as v
      from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt') then
    raise exception 'sort is one of name, createdAt' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller sees (row security decides), or null.
create or replace function "better_supabase"."get_collection"(collection uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at")
  from "better_supabase"."subject_collections" x
  where x."id" = get_collection.collection
$$;
revoke execute on function "better_supabase"."get_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_collection"(uuid) to authenticated, service_role;

-- Adds records to the end of a collection, in the order given. Ids already
-- in it are skipped; one the caller can't read fails the whole call.
-- subject_type, when given, must be the collection's.
create or replace function "better_supabase"."create_collection_entries"(collection uuid, subject_ids text[], subject_type text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_last text;
  v_rank text;
  v_added text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(create_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = create_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  if create_collection_entries.subject_type is not null and create_collection_entries.subject_type <> v_row."subject_type" then
    raise exception 'the collection holds another subject type' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_MISMATCH';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", create_collection_entries.subject_ids;
    end if;
  end;
  select max(e."rank") into v_last from "better_supabase"."subject_collection_entries" e where e."collection_id" = v_row."id";
  for v_id in
    select u.id from unnest(coalesce(create_collection_entries.subject_ids, '{}')) with ordinality u (id, n)
    where u.id is not null
    group by u.id order by min(u.n)
  loop
    if not false then
      raise exception 'a record is unknown or not readable in this organization' using errcode = '42501', hint = 'COLLECTION_SUBJECT_FORBIDDEN';
    end if;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."subject_collection_entries" ("collection_id", "tenant_id", "subject_type", "subject_id", "rank", "added_by")
    values (v_row."id", v_row."tenant_id", v_row."subject_type", v_id, v_rank, auth.uid())
    on conflict ("collection_id", "subject_id") do nothing;
    if found then
      v_last := v_rank;
      v_added := v_added || v_id;
      null;
    end if;
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", v_added;
    end if;
  end;
  return jsonb_build_object('added', to_jsonb(v_added));
end;
$$;
revoke execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) from public, anon;
grant execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) to authenticated, service_role;

-- Removes the records the caller can read from a collection; returns how many.
create or replace function "better_supabase"."delete_collection_entries"(collection uuid, subject_ids text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(delete_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = delete_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  for v_id in
    delete from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = v_row."id"
      and e."subject_id" = any (coalesce(delete_collection_entries.subject_ids, '{}'))
      and (auth.role() = 'service_role' or "better_supabase"."can_subject"(e."subject_type", e."subject_id", 'read'))
    returning e."subject_id"
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) to authenticated, service_role;

create or replace function "better_supabase"."rank_collection_entry"(collection uuid, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_collection_entry.rank is null or rank_collection_entry.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'COLLECTION_RANK_INVALID';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rank_collection_entry.collection;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  update "better_supabase"."subject_collection_entries" e set "rank" = rank_collection_entry.rank
  where e."collection_id" = v_row."id" and e."subject_id" = rank_collection_entry.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) to authenticated, service_role;

-- A page of a collection's entries in rank order, with each record's title
-- and URL. after_rank and after_id continue after the previous page's last
-- entry. Entries whose record the caller can't read are left out.
create or replace function "better_supabase"."collection_entries"(collection uuid, after_rank text, after_id text, page_size integer)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.rank, p.id), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'collectionId', e."collection_id",
      'subjectType', e."subject_type",
      'subjectId', e."subject_id",
      'rank', e."rank",
      'addedBy', e."added_by",
      'addedAt', e."added_at",
      'title', "better_supabase"."subject_title"(e."subject_type", e."subject_id"),
      'url', "better_supabase"."subject_url"(e."subject_type", e."subject_id")
    ) as value, e."rank" as rank, e."subject_id" collate "C" as id
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_entries.collection
      and (collection_entries.after_rank is null
        or (e."rank", e."subject_id" collate "C") > (collection_entries.after_rank collate "C", coalesce(collection_entries.after_id, '') collate "C"))
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_entries.page_size, 50), 1), 200)
  ) p
$$;
revoke execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) to authenticated, service_role;

-- The ids of a collection's records the caller can read, in rank order, at
-- most max_ids (default 500, up to 1000): a saved view's "in list" filter.
create or replace function "better_supabase"."collection_subject_ids"(collection uuid, max_ids integer)
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(array_agg(p.id order by p.rank, p.id), '{}')
  from (
    select e."subject_id" collate "C" as id, e."rank" as rank
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_subject_ids.collection
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_subject_ids.max_ids, 500), 1), 1000)
  ) p
$$;
revoke execute on function "better_supabase"."collection_subject_ids"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."collection_subject_ids"(uuid, integer) to authenticated, service_role;

-- The active collections the caller sees that hold a record, by name.
create or replace function "better_supabase"."collections_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  join "better_supabase"."subject_collection_entries" e on e."collection_id" = x."id"
  where e."subject_type" = collections_of.subject_type
    and e."subject_id" = collections_of.subject_id
    and x."archived_at" is null
$$;
revoke execute on function "better_supabase"."collections_of"(text, text) from public, anon;
grant execute on function "better_supabase"."collections_of"(text, text) to authenticated, service_role;

-- Stars a record the caller can read, at the end of their favorites. A
-- record already starred keeps its place.
create or replace function "better_supabase"."star_subject"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'a star needs a signed-in user' using errcode = '22023', hint = 'FAVORITE_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', star_subject.tenant, 'collections.read'), false) then
    raise exception 'not allowed to star records' using errcode = '42501', hint = 'FAVORITE_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'FAVORITE_SUBJECT_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id
  ) then
    select max(f."rank") into v_last from "better_supabase"."collection_favorites" f
      where f."user_id" = v_user and f."tenant_id" = star_subject.tenant;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."collection_favorites" ("user_id", "tenant_id", "subject_type", "subject_id", "rank")
    values (v_user, star_subject.tenant, star_subject.subject_type, star_subject.subject_id, v_rank)
    on conflict ("user_id", "subject_type", "subject_id") do nothing;
  end if;
  return (select jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id);
end;
$$;
revoke execute on function "better_supabase"."star_subject"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."star_subject"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."unstar_subject"(subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_favorites" f
  where f."user_id" = auth.uid() and f."subject_type" = unstar_subject.subject_type and f."subject_id" = unstar_subject.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."unstar_subject"(text, text) from public, anon;
grant execute on function "better_supabase"."unstar_subject"(text, text) to authenticated, service_role;

create or replace function "better_supabase"."rank_star"(subject_type text, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_star.rank is null or rank_star.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'FAVORITE_RANK_INVALID';
  end if;
  update "better_supabase"."collection_favorites" f set "rank" = rank_star.rank
  where f."user_id" = auth.uid() and f."subject_type" = rank_star.subject_type and f."subject_id" = rank_star.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_star"(text, text, text) from public, anon;
grant execute on function "better_supabase"."rank_star"(text, text, text) to authenticated, service_role;

-- The caller's stars in a tenant in sidebar order, with each record's title
-- and URL: every subject type when subject_type is null.
create or replace function "better_supabase"."starred_subjects"(tenant uuid, subject_type text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") || jsonb_build_object(
      'title', "better_supabase"."subject_title"(f."subject_type", f."subject_id"),
      'url', "better_supabase"."subject_url"(f."subject_type", f."subject_id"))
    order by f."rank", f."subject_type", f."subject_id" collate "C"), '[]'::jsonb)
  from "better_supabase"."collection_favorites" f
  where f."user_id" = (select auth.uid())
    and f."tenant_id" = starred_subjects.tenant
    and (starred_subjects.subject_type is null or f."subject_type" = starred_subjects.subject_type)
$$;
revoke execute on function "better_supabase"."starred_subjects"(uuid, text) from public, anon;
grant execute on function "better_supabase"."starred_subjects"(uuid, text) to authenticated, service_role;

-- Saves a record the caller can read for later. Saving it again replaces the
-- note and reminder and reopens a completed item.
create or replace function "better_supabase"."upsert_for_later"(tenant uuid, subject_type text, subject_id text, note text default null, remind_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_note text := nullif(btrim(upsert_for_later.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'saving for later needs a signed-in user' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_for_later.tenant, 'collections.read'), false) then
    raise exception 'not allowed to save records' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'SAVED_ITEM_SUBJECT_FORBIDDEN';
  end if;
  if length(v_note) > 1000 then
    raise exception 'a note holds at most 1000 characters' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if upsert_for_later.remind_at is not null and upsert_for_later.remind_at <= now() then
    raise exception 'the reminder time must be in the future' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  insert into "better_supabase"."saved_items" ("user_id", "tenant_id", "subject_type", "subject_id", "note", "remind_at")
  values (v_user, upsert_for_later.tenant, upsert_for_later.subject_type, upsert_for_later.subject_id, v_note, upsert_for_later.remind_at)
  on conflict ("user_id", "subject_type", "subject_id") do update
    set "note" = excluded."note",
      "remind_at" = excluded."remind_at",
      "reminded_at" = null,
      "completed_at" = null;
  return (select jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") from "better_supabase"."saved_items" s
    where s."user_id" = v_user and s."subject_type" = upsert_for_later.subject_type and s."subject_id" = upsert_for_later.subject_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) to authenticated, service_role;

-- Marks one of the caller's saved items completed, or open again with
-- completed false.
create or replace function "better_supabase"."complete_saved_item"(item uuid, completed boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."saved_items" s
    set "completed_at" = case when complete_saved_item.completed then coalesce(s."completed_at", now()) end
    where s."id" = complete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_saved_item"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."complete_saved_item"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."delete_saved_item"(item uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."saved_items" s
    where s."id" = delete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."delete_saved_item"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_saved_item"(uuid) to authenticated, service_role;

-- The caller's saved items in a tenant, the newest first, with each record's
-- title and URL: the open ones, or the completed ones with completed true.
create or replace function "better_supabase"."list_saved_items"(tenant uuid, completed boolean default false, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(item order by created_at desc, id desc), '[]'::jsonb)
  from (
    select s."created_at" as created_at, s."id" as id, jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") || jsonb_build_object(
        'title', "better_supabase"."subject_title"(s."subject_type", s."subject_id"),
        'url', "better_supabase"."subject_url"(s."subject_type", s."subject_id")) as item
    from "better_supabase"."saved_items" s
    where s."user_id" = (select auth.uid())
      and s."tenant_id" = list_saved_items.tenant
      and (s."completed_at" is not null) = coalesce(list_saved_items.completed, false)
      and (list_saved_items.before is null
        or (s."created_at", s."id") < (list_saved_items.before, coalesce(list_saved_items.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
    order by s."created_at" desc, s."id" desc
    limit least(greatest(coalesce(list_saved_items.max_rows, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) to authenticated, service_role;

-- Service role. Claims the open saved items whose reminder time has passed,
-- records saved_item.reminded for each and returns them. A claimed item is not
-- returned again until it is saved with a new reminder.
create or replace function "better_supabase"."remind_due_saved_items"(max_rows integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."saved_items"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not auth.role() = 'service_role' then
    raise exception 'only the service role sends saved item reminders' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."saved_items" s set "reminded_at" = now()
    where s."id" in (
      select d."id" from "better_supabase"."saved_items" d
      where d."remind_at" <= now() and d."reminded_at" is null and d."completed_at" is null
      order by d."remind_at", d."id"
      limit least(greatest(coalesce(remind_due_saved_items.max_rows, 100), 1), 500)
      for update skip locked
    )
    returning s.*
  loop
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', v_row."id",
      'organizationId', v_row."tenant_id",
      'userId', v_row."user_id",
      'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id",
      'note', v_row."note",
      'remindAt', v_row."remind_at",
      'remindedAt', v_row."reminded_at",
      'completedAt', v_row."completed_at",
      'createdAt', v_row."created_at"));
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."remind_due_saved_items"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."remind_due_saved_items"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."subject_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."subject_collection_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collection_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collection_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collection_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."collection_favorites" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."collection_favorites" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."collection_favorites" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."collection_favorites" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."saved_items" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."saved_items" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."saved_items" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."saved_items" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "subject_collection_entries_tenant_idx" on "better_supabase"."subject_collection_entries" ("tenant_id");
create index "collection_favorites_tenant_idx" on "better_supabase"."collection_favorites" ("tenant_id");
create index "saved_items_tenant_idx" on "better_supabase"."saved_items" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."subject_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block-data collections
-- @bsb-hash sha256:5cfc756ef45516c641430f0bc9a3e1bbf70862c367e4ff02a7bddb4e6079f24f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('collections', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block collections@3 managed
-- @bsb-hash sha256:04727808dc92a122f3f5d5a5863f6c383bd916019302fe6371b121a379046497
-- Favorites (a member's ranked stars on any registered record), lists (named, static collections of one subject type owned by a user, a team or the organization) and saved items (a member's records to come back to, with a note and a reminder), with entries hidden unless the caller can read their record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Favorites (a member's starred records, ranked for a sidebar), lists (named,
-- static collections of one subject type) and saved items (a member's records
-- to come back to, with a reminder) on config.recordTypes records.

create table "better_supabase"."subject_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "scope" text not null default 'user' constraint bsb_subject_collections_scope_check check ("scope" in ('user', 'team', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "name" text not null constraint bsb_subject_collections_name_check check (length("name") >= 1 and length("name") <= 120),
  "description" text constraint bsb_subject_collections_description_check check (length("description") <= 2000),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_subject_collections_check check ("scope" <> 'user' or "owner_id" is not null),
  constraint bsb_subject_collections_check1 check ("scope" <> 'team' or "team_id" is not null)
);
create index subject_collections_tenant_type_idx on "better_supabase"."subject_collections" ("tenant_id", "subject_type", lower("name"));
create index subject_collections_owner_idx on "better_supabase"."subject_collections" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."subject_collections" enable row level security;
revoke all on "better_supabase"."subject_collections" from public, anon, authenticated;
grant select on "better_supabase"."subject_collections" to authenticated;
grant all on "better_supabase"."subject_collections" to service_role;

create table "better_supabase"."subject_collection_entries" (
  "collection_id" uuid not null references "better_supabase"."subject_collections" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "added_by" uuid,
  "added_at" timestamptz not null default now(),
  primary key ("collection_id", "subject_id")
);
create index subject_collection_entries_rank_idx on "better_supabase"."subject_collection_entries" ("collection_id", "rank", "subject_id");
create index subject_collection_entries_subject_idx on "better_supabase"."subject_collection_entries" ("subject_type", "subject_id");
alter table "better_supabase"."subject_collection_entries" enable row level security;
revoke all on "better_supabase"."subject_collection_entries" from public, anon, authenticated;
grant select on "better_supabase"."subject_collection_entries" to authenticated;
grant all on "better_supabase"."subject_collection_entries" to service_role;

create table "better_supabase"."collection_favorites" (
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "created_at" timestamptz not null default now(),
  primary key ("user_id", "subject_type", "subject_id")
);
create index "collection_favorites_user_rank_idx" on "better_supabase"."collection_favorites" ("user_id", "tenant_id", "rank");
create index "collection_favorites_subject_idx" on "better_supabase"."collection_favorites" ("subject_type", "subject_id");
alter table "better_supabase"."collection_favorites" enable row level security;
revoke all on "better_supabase"."collection_favorites" from public, anon, authenticated;
grant select on "better_supabase"."collection_favorites" to authenticated;
grant all on "better_supabase"."collection_favorites" to service_role;

create table "better_supabase"."collection_star_folders" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_collection_star_folders_name_check check (length("name") >= 1 and length("name") <= 120),
  "rank" text collate "C" not null default 'V'
);
alter table "better_supabase"."collection_star_folders" enable row level security;
alter table "better_supabase"."collection_favorites" add column "folder_id" uuid references "better_supabase"."collection_star_folders" ("id") on delete set null;
create index "collection_star_folders_user_idx" on "better_supabase"."collection_star_folders" ("user_id");
create index "collection_favorites_folder_idx" on "better_supabase"."collection_favorites" ("folder_id") where "folder_id" is not null;

create or replace function "better_supabase"."save_star_folder"(tenant uuid, id uuid, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."collection_star_folders";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if save_star_folder.id is null then
    insert into "better_supabase"."collection_star_folders" ("user_id", "tenant_id", "name")
    values (auth.uid(), save_star_folder.tenant, save_star_folder.name)
    returning * into v_row;
  else
    update "better_supabase"."collection_star_folders" x
    set "name" = save_star_folder.name
    where x."id" = save_star_folder.id and x."user_id" = auth.uid()
    returning * into v_row;
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_star_folder"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_star_folders" x
  where x."id" = remove_star_folder.id and x."user_id" = auth.uid();
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."remove_star_folder"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_star_folder"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."move_star"(subject_type text, subject_id text, folder uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."collection_favorites" x
  set "folder_id" = move_star.folder
  where x."user_id" = auth.uid()
    and x."subject_type" = move_star.subject_type
    and x."subject_id" = move_star.subject_id;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."move_star"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."move_star"(text, text, uuid) to authenticated, service_role;


create table "better_supabase"."saved_items" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "note" text constraint bsb_saved_items_note_check check (length("note") <= 1000),
  "remind_at" timestamptz,
  "reminded_at" timestamptz,
  "completed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("user_id", "subject_type", "subject_id")
);
create index saved_items_user_idx on "better_supabase"."saved_items" ("user_id", "tenant_id", "created_at" desc, "id" desc);
create index saved_items_subject_idx on "better_supabase"."saved_items" ("subject_type", "subject_id");
create index saved_items_due_idx on "better_supabase"."saved_items" ("remind_at") where "reminded_at" is null and "completed_at" is null;
alter table "better_supabase"."saved_items" enable row level security;
revoke all on "better_supabase"."saved_items" from public, anon, authenticated;
grant select on "better_supabase"."saved_items" to authenticated;
grant all on "better_supabase"."saved_items" to service_role;

-- A collection is visible to its owner, its team's members or the whole
-- tenant. An entry is visible when its collection is and the caller can
-- read its record, so a shared list never shows a record to someone who
-- can't open it. Stars and saved items are the caller's own.
create policy bsb_subject_collections_read on "better_supabase"."subject_collections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))) and (
  ("scope" = 'user' and "owner_id" = (select auth.uid()))
  or ("scope" = 'team' and "team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
  or "scope" = 'tenant'
));
create policy bsb_subject_collection_entries_read on "better_supabase"."subject_collection_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and exists (select 1 from "better_supabase"."subject_collections" c where c."id" = "collection_id")
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_collection_favorites_read on "better_supabase"."collection_favorites"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_saved_items_read on "better_supabase"."saved_items"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- A list of one subject type, owned by the caller (scope user), a team
-- they belong to, or the whole tenant. Shared scopes need collections.share.

create or replace function "better_supabase"."create_collection"(tenant uuid, subject_type text, name text, scope text, team text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_scope text := coalesce(create_collection.scope, 'user');
  v_name text := nullif(trim(create_collection.name), '');
  v_service boolean := auth.role() = 'service_role';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_scope not in ('user', 'team', 'tenant') then
    raise exception 'scope must be user, team or tenant' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if create_collection.subject_type is null or not (create_collection.subject_type = any ('{}'::text[])) then
    raise exception 'not a subject type in config.recordTypes' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_UNKNOWN';
  end if;
  if v_name is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  if not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.write'), false)) then
    raise exception 'not allowed to create collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'user' and auth.uid() is null then
    raise exception 'a personal collection needs a signed-in user' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_scope <> 'user' and not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.share'), false)) then
    raise exception 'not allowed to share collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'team' then
    if create_collection.team is null then
      raise exception 'a team collection needs a team' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    if not (v_service or create_collection.team in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t)) then
      raise exception 'not a member of this team' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_create"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using create_collection.tenant, create_collection.subject_type, v_scope;
    end if;
  end;
  insert into "better_supabase"."subject_collections" ("tenant_id", "subject_type", "scope", "owner_id", "team_id", "name", "description", "created_by")
  values (create_collection.tenant, create_collection.subject_type, v_scope,
    case when v_scope = 'user' then auth.uid() end,
    case when v_scope = 'team' then create_collection.team end,
    v_name, nullif(trim(create_collection.description), ''), auth.uid())
  returning "id" into v_id;
  perform "better_supabase".emit_event(
    'collection.created',
    jsonb_build_object('organizationId', create_collection.tenant, 'collectionId', v_id, 'subjectType', create_collection.subject_type, 'name', v_name, 'scope', v_scope),
    'collections/' || v_id::text,
    (create_collection.tenant::text)::text,
    null,
    'better-supabase/collections'
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_id);
end;
$$;
revoke execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) to authenticated, service_role;

-- A null name keeps it; an empty description clears it, a null one keeps it.

create or replace function "better_supabase"."rename_collection"(collection uuid, name text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rename_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if rename_collection.name is not null and nullif(trim(rename_collection.name), '') is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  update "better_supabase"."subject_collections" x set
    "name" = coalesce(trim(rename_collection.name), x."name"),
    "description" = case when rename_collection.description is null then x."description"
      else nullif(trim(rename_collection.description), '') end,
    "updated_at" = now()
  where x."id" = v_row."id";
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_row."id");
end;
$$;
revoke execute on function "better_supabase"."rename_collection"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rename_collection"(uuid, text, text) to authenticated, service_role;

-- Archives a collection (archived true) or restores it. An archived
-- collection keeps its entries but takes no changes to them.
create or replace function "better_supabase"."archive_collection"(collection uuid, archived boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = archive_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  update "better_supabase"."subject_collections" x set
    "archived_at" = case when coalesce(archive_collection.archived, true) then coalesce(x."archived_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id";
  if coalesce(archive_collection.archived, true) and v_row."archived_at" is null then
    perform "better_supabase".emit_event(
    'collection.archived',
    jsonb_build_object('organizationId', v_row."tenant_id", 'collectionId', v_row."id", 'subjectType', v_row."subject_type", 'name', v_row."name"),
    'collections/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/collections'
  );
  elsif not coalesce(archive_collection.archived, true) and v_row."archived_at" is not null then
    perform "better_supabase".emit_event(
    'collection.restored',
    jsonb_build_object('organizationId', v_row."tenant_id", 'collectionId', v_row."id", 'subjectType', v_row."subject_type", 'name', v_row."name"),
    'collections/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/collections'
  );
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."archive_collection"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_collection"(uuid, boolean) to authenticated, service_role;

-- The collections the caller sees in a tenant, by name: every subject type
-- when subject_type is null, archived ones only with include_archived.
create or replace function "better_supabase"."list_collections"(tenant uuid, subject_type text, include_archived boolean)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  where x."tenant_id" = list_collections.tenant
    and (list_collections.subject_type is null or x."subject_type" = list_collections.subject_type)
    and (coalesce(list_collections.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_collections"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_collections"(uuid, text, boolean) to authenticated, service_role;

-- The collections the caller sees as a keyset page, by name (ADR 1077). filters
-- is { subjectType, scope (each a value or a list), includeArchived (true),
-- search, sort (name, createdAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. Row security decides what is visible.
create or replace function "better_supabase"."page_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_collections.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('subjectType', 'scope') then
      raise exception 'facet is one of subjectType, scope' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'subjectType' then (x."subject_type")::text when 'scope' then (x."scope"::text)::text end) as v
      from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt') then
    raise exception 'sort is one of name, createdAt' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller sees (row security decides), or null.
create or replace function "better_supabase"."get_collection"(collection uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at")
  from "better_supabase"."subject_collections" x
  where x."id" = get_collection.collection
$$;
revoke execute on function "better_supabase"."get_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_collection"(uuid) to authenticated, service_role;

-- Adds records to the end of a collection, in the order given. Ids already
-- in it are skipped; one the caller can't read fails the whole call.
-- subject_type, when given, must be the collection's.
create or replace function "better_supabase"."create_collection_entries"(collection uuid, subject_ids text[], subject_type text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_last text;
  v_rank text;
  v_added text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(create_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = create_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  if create_collection_entries.subject_type is not null and create_collection_entries.subject_type <> v_row."subject_type" then
    raise exception 'the collection holds another subject type' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_MISMATCH';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", create_collection_entries.subject_ids;
    end if;
  end;
  select max(e."rank") into v_last from "better_supabase"."subject_collection_entries" e where e."collection_id" = v_row."id";
  for v_id in
    select u.id from unnest(coalesce(create_collection_entries.subject_ids, '{}')) with ordinality u (id, n)
    where u.id is not null
    group by u.id order by min(u.n)
  loop
    if not false then
      raise exception 'a record is unknown or not readable in this organization' using errcode = '42501', hint = 'COLLECTION_SUBJECT_FORBIDDEN';
    end if;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."subject_collection_entries" ("collection_id", "tenant_id", "subject_type", "subject_id", "rank", "added_by")
    values (v_row."id", v_row."tenant_id", v_row."subject_type", v_id, v_rank, auth.uid())
    on conflict ("collection_id", "subject_id") do nothing;
    if found then
      v_last := v_rank;
      v_added := v_added || v_id;
      perform "better_supabase".emit_event(
    'collection.entry_added',
    jsonb_build_object('organizationId', v_row."tenant_id", 'collectionId', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_id),
    'collections/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/collections'
  );
    end if;
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", v_added;
    end if;
  end;
  return jsonb_build_object('added', to_jsonb(v_added));
end;
$$;
revoke execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) from public, anon;
grant execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) to authenticated, service_role;

-- Removes the records the caller can read from a collection; returns how many.
create or replace function "better_supabase"."delete_collection_entries"(collection uuid, subject_ids text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(delete_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = delete_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  for v_id in
    delete from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = v_row."id"
      and e."subject_id" = any (coalesce(delete_collection_entries.subject_ids, '{}'))
      and (auth.role() = 'service_role' or "better_supabase"."can_subject"(e."subject_type", e."subject_id", 'read'))
    returning e."subject_id"
  loop
    v_count := v_count + 1;
    perform "better_supabase".emit_event(
    'collection.entry_removed',
    jsonb_build_object('organizationId', v_row."tenant_id", 'collectionId', v_row."id", 'subjectType', v_row."subject_type", 'subjectId', v_id),
    'collections/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/collections'
  );
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) to authenticated, service_role;

create or replace function "better_supabase"."rank_collection_entry"(collection uuid, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_collection_entry.rank is null or rank_collection_entry.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'COLLECTION_RANK_INVALID';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rank_collection_entry.collection;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  update "better_supabase"."subject_collection_entries" e set "rank" = rank_collection_entry.rank
  where e."collection_id" = v_row."id" and e."subject_id" = rank_collection_entry.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) to authenticated, service_role;

-- A page of a collection's entries in rank order, with each record's title
-- and URL. after_rank and after_id continue after the previous page's last
-- entry. Entries whose record the caller can't read are left out.
create or replace function "better_supabase"."collection_entries"(collection uuid, after_rank text, after_id text, page_size integer)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.rank, p.id), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'collectionId', e."collection_id",
      'subjectType', e."subject_type",
      'subjectId', e."subject_id",
      'rank', e."rank",
      'addedBy', e."added_by",
      'addedAt', e."added_at",
      'title', "better_supabase"."subject_title"(e."subject_type", e."subject_id"),
      'url', "better_supabase"."subject_url"(e."subject_type", e."subject_id")
    ) as value, e."rank" as rank, e."subject_id" collate "C" as id
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_entries.collection
      and (collection_entries.after_rank is null
        or (e."rank", e."subject_id" collate "C") > (collection_entries.after_rank collate "C", coalesce(collection_entries.after_id, '') collate "C"))
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_entries.page_size, 50), 1), 200)
  ) p
$$;
revoke execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) to authenticated, service_role;

-- The ids of a collection's records the caller can read, in rank order, at
-- most max_ids (default 500, up to 1000): a saved view's "in list" filter.
create or replace function "better_supabase"."collection_subject_ids"(collection uuid, max_ids integer)
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(array_agg(p.id order by p.rank, p.id), '{}')
  from (
    select e."subject_id" collate "C" as id, e."rank" as rank
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_subject_ids.collection
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_subject_ids.max_ids, 500), 1), 1000)
  ) p
$$;
revoke execute on function "better_supabase"."collection_subject_ids"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."collection_subject_ids"(uuid, integer) to authenticated, service_role;

-- The active collections the caller sees that hold a record, by name.
create or replace function "better_supabase"."collections_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  join "better_supabase"."subject_collection_entries" e on e."collection_id" = x."id"
  where e."subject_type" = collections_of.subject_type
    and e."subject_id" = collections_of.subject_id
    and x."archived_at" is null
$$;
revoke execute on function "better_supabase"."collections_of"(text, text) from public, anon;
grant execute on function "better_supabase"."collections_of"(text, text) to authenticated, service_role;

-- Stars a record the caller can read, at the end of their favorites. A
-- record already starred keeps its place.
create or replace function "better_supabase"."star_subject"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'a star needs a signed-in user' using errcode = '22023', hint = 'FAVORITE_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', star_subject.tenant, 'collections.read'), false) then
    raise exception 'not allowed to star records' using errcode = '42501', hint = 'FAVORITE_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'FAVORITE_SUBJECT_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id
  ) then
    select max(f."rank") into v_last from "better_supabase"."collection_favorites" f
      where f."user_id" = v_user and f."tenant_id" = star_subject.tenant;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."collection_favorites" ("user_id", "tenant_id", "subject_type", "subject_id", "rank")
    values (v_user, star_subject.tenant, star_subject.subject_type, star_subject.subject_id, v_rank)
    on conflict ("user_id", "subject_type", "subject_id") do nothing;
  end if;
  return (select jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id);
end;
$$;
revoke execute on function "better_supabase"."star_subject"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."star_subject"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."unstar_subject"(subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_favorites" f
  where f."user_id" = auth.uid() and f."subject_type" = unstar_subject.subject_type and f."subject_id" = unstar_subject.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."unstar_subject"(text, text) from public, anon;
grant execute on function "better_supabase"."unstar_subject"(text, text) to authenticated, service_role;

create or replace function "better_supabase"."rank_star"(subject_type text, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_star.rank is null or rank_star.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'FAVORITE_RANK_INVALID';
  end if;
  update "better_supabase"."collection_favorites" f set "rank" = rank_star.rank
  where f."user_id" = auth.uid() and f."subject_type" = rank_star.subject_type and f."subject_id" = rank_star.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_star"(text, text, text) from public, anon;
grant execute on function "better_supabase"."rank_star"(text, text, text) to authenticated, service_role;

-- The caller's stars in a tenant in sidebar order, with each record's title
-- and URL: every subject type when subject_type is null.
create or replace function "better_supabase"."starred_subjects"(tenant uuid, subject_type text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") || jsonb_build_object(
      'title', "better_supabase"."subject_title"(f."subject_type", f."subject_id"),
      'url', "better_supabase"."subject_url"(f."subject_type", f."subject_id"))
    order by f."rank", f."subject_type", f."subject_id" collate "C"), '[]'::jsonb)
  from "better_supabase"."collection_favorites" f
  where f."user_id" = (select auth.uid())
    and f."tenant_id" = starred_subjects.tenant
    and (starred_subjects.subject_type is null or f."subject_type" = starred_subjects.subject_type)
$$;
revoke execute on function "better_supabase"."starred_subjects"(uuid, text) from public, anon;
grant execute on function "better_supabase"."starred_subjects"(uuid, text) to authenticated, service_role;

-- Saves a record the caller can read for later. Saving it again replaces the
-- note and reminder and reopens a completed item.
create or replace function "better_supabase"."upsert_for_later"(tenant uuid, subject_type text, subject_id text, note text default null, remind_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_note text := nullif(btrim(upsert_for_later.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'saving for later needs a signed-in user' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_for_later.tenant, 'collections.read'), false) then
    raise exception 'not allowed to save records' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'SAVED_ITEM_SUBJECT_FORBIDDEN';
  end if;
  if length(v_note) > 1000 then
    raise exception 'a note holds at most 1000 characters' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if upsert_for_later.remind_at is not null and upsert_for_later.remind_at <= now() then
    raise exception 'the reminder time must be in the future' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  insert into "better_supabase"."saved_items" ("user_id", "tenant_id", "subject_type", "subject_id", "note", "remind_at")
  values (v_user, upsert_for_later.tenant, upsert_for_later.subject_type, upsert_for_later.subject_id, v_note, upsert_for_later.remind_at)
  on conflict ("user_id", "subject_type", "subject_id") do update
    set "note" = excluded."note",
      "remind_at" = excluded."remind_at",
      "reminded_at" = null,
      "completed_at" = null;
  return (select jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") from "better_supabase"."saved_items" s
    where s."user_id" = v_user and s."subject_type" = upsert_for_later.subject_type and s."subject_id" = upsert_for_later.subject_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) to authenticated, service_role;

-- Marks one of the caller's saved items completed, or open again with
-- completed false.
create or replace function "better_supabase"."complete_saved_item"(item uuid, completed boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."saved_items" s
    set "completed_at" = case when complete_saved_item.completed then coalesce(s."completed_at", now()) end
    where s."id" = complete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_saved_item"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."complete_saved_item"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."delete_saved_item"(item uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."saved_items" s
    where s."id" = delete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."delete_saved_item"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_saved_item"(uuid) to authenticated, service_role;

-- The caller's saved items in a tenant, the newest first, with each record's
-- title and URL: the open ones, or the completed ones with completed true.
create or replace function "better_supabase"."list_saved_items"(tenant uuid, completed boolean default false, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(item order by created_at desc, id desc), '[]'::jsonb)
  from (
    select s."created_at" as created_at, s."id" as id, jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") || jsonb_build_object(
        'title', "better_supabase"."subject_title"(s."subject_type", s."subject_id"),
        'url', "better_supabase"."subject_url"(s."subject_type", s."subject_id")) as item
    from "better_supabase"."saved_items" s
    where s."user_id" = (select auth.uid())
      and s."tenant_id" = list_saved_items.tenant
      and (s."completed_at" is not null) = coalesce(list_saved_items.completed, false)
      and (list_saved_items.before is null
        or (s."created_at", s."id") < (list_saved_items.before, coalesce(list_saved_items.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
    order by s."created_at" desc, s."id" desc
    limit least(greatest(coalesce(list_saved_items.max_rows, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) to authenticated, service_role;

-- Service role. Claims the open saved items whose reminder time has passed,
-- records saved_item.reminded for each and returns them. A claimed item is not
-- returned again until it is saved with a new reminder.
create or replace function "better_supabase"."remind_due_saved_items"(max_rows integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."saved_items"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not auth.role() = 'service_role' then
    raise exception 'only the service role sends saved item reminders' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."saved_items" s set "reminded_at" = now()
    where s."id" in (
      select d."id" from "better_supabase"."saved_items" d
      where d."remind_at" <= now() and d."reminded_at" is null and d."completed_at" is null
      order by d."remind_at", d."id"
      limit least(greatest(coalesce(remind_due_saved_items.max_rows, 100), 1), 500)
      for update skip locked
    )
    returning s.*
  loop
    perform "better_supabase".emit_event(
    'saved_item.reminded',
    jsonb_strip_nulls(jsonb_build_object('organizationId', v_row."tenant_id", 'savedItemId', v_row."id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'note', v_row."note", 'remindAt', v_row."remind_at")),
    'saved-items/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/collections'
  );
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', v_row."id",
      'organizationId', v_row."tenant_id",
      'userId', v_row."user_id",
      'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id",
      'note', v_row."note",
      'remindAt', v_row."remind_at",
      'remindedAt', v_row."reminded_at",
      'completedAt', v_row."completed_at",
      'createdAt', v_row."created_at"));
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."remind_due_saved_items"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."remind_due_saved_items"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."subject_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."subject_collection_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collection_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collection_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collection_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."collection_favorites" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."collection_favorites" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."collection_favorites" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."collection_favorites" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."saved_items" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."saved_items" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."saved_items" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."saved_items" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "subject_collection_entries_tenant_idx" on "better_supabase"."subject_collection_entries" ("tenant_id");
create index "collection_favorites_tenant_idx" on "better_supabase"."collection_favorites" ("tenant_id");
create index "saved_items_tenant_idx" on "better_supabase"."saved_items" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."subject_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.subject_collections deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"subject_collection","event_prefix":"subject_collection","archive_column":"archived_at"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block-data collections
-- @bsb-hash sha256:5cfc756ef45516c641430f0bc9a3e1bbf70862c367e4ff02a7bddb4e6079f24f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('collections', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block collections@3 managed
-- @bsb-hash sha256:8289eaee495733c5a44dfe6c37bb0fd38d7a32d05694706996d94086a8fff795
-- Favorites (a member's ranked stars on any registered record), lists (named, static collections of one subject type owned by a user, a team or the organization) and saved items (a member's records to come back to, with a note and a reminder), with entries hidden unless the caller can read their record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Favorites (a member's starred records, ranked for a sidebar), lists (named,
-- static collections of one subject type) and saved items (a member's records
-- to come back to, with a reminder) on config.recordTypes records.

create table "app_private"."subject_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "scope" text not null default 'user' constraint bsb_subject_collections_scope_check check ("scope" in ('user', 'team', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "name" text not null constraint bsb_subject_collections_name_check check (length("name") >= 1 and length("name") <= 120),
  "description" text constraint bsb_subject_collections_description_check check (length("description") <= 2000),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_subject_collections_check check ("scope" <> 'user' or "owner_id" is not null),
  constraint bsb_subject_collections_check1 check ("scope" <> 'team' or "team_id" is not null)
);
create index subject_collections_tenant_type_idx on "app_private"."subject_collections" ("tenant_id", "subject_type", lower("name"));
create index subject_collections_owner_idx on "app_private"."subject_collections" ("owner_id") where "owner_id" is not null;
alter table "app_private"."subject_collections" enable row level security;
revoke all on "app_private"."subject_collections" from public, anon, authenticated;
grant select on "app_private"."subject_collections" to authenticated;
grant all on "app_private"."subject_collections" to service_role;

create table "app_private"."subject_collection_entries" (
  "collection_id" uuid not null references "app_private"."subject_collections" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "added_by" uuid,
  "added_at" timestamptz not null default now(),
  primary key ("collection_id", "subject_id")
);
create index subject_collection_entries_rank_idx on "app_private"."subject_collection_entries" ("collection_id", "rank", "subject_id");
create index subject_collection_entries_subject_idx on "app_private"."subject_collection_entries" ("subject_type", "subject_id");
alter table "app_private"."subject_collection_entries" enable row level security;
revoke all on "app_private"."subject_collection_entries" from public, anon, authenticated;
grant select on "app_private"."subject_collection_entries" to authenticated;
grant all on "app_private"."subject_collection_entries" to service_role;

create table "app_private"."collection_favorites" (
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "created_at" timestamptz not null default now(),
  primary key ("user_id", "subject_type", "subject_id")
);
create index "collection_favorites_user_rank_idx" on "app_private"."collection_favorites" ("user_id", "tenant_id", "rank");
create index "collection_favorites_subject_idx" on "app_private"."collection_favorites" ("subject_type", "subject_id");
alter table "app_private"."collection_favorites" enable row level security;
revoke all on "app_private"."collection_favorites" from public, anon, authenticated;
grant select on "app_private"."collection_favorites" to authenticated;
grant all on "app_private"."collection_favorites" to service_role;

create table "app_private"."collection_star_folders" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_collection_star_folders_name_check check (length("name") >= 1 and length("name") <= 120),
  "rank" text collate "C" not null default 'V'
);
alter table "app_private"."collection_star_folders" enable row level security;
alter table "app_private"."collection_favorites" add column "folder_id" uuid references "app_private"."collection_star_folders" ("id") on delete set null;
create index "collection_star_folders_user_idx" on "app_private"."collection_star_folders" ("user_id");
create index "collection_favorites_folder_idx" on "app_private"."collection_favorites" ("folder_id") where "folder_id" is not null;

create or replace function "app_private"."save_star_folder"(tenant uuid, id uuid, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."collection_star_folders";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if save_star_folder.id is null then
    insert into "app_private"."collection_star_folders" ("user_id", "tenant_id", "name")
    values (auth.uid(), save_star_folder.tenant, save_star_folder.name)
    returning * into v_row;
  else
    update "app_private"."collection_star_folders" x
    set "name" = save_star_folder.name
    where x."id" = save_star_folder.id and x."user_id" = auth.uid()
    returning * into v_row;
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "app_private"."save_star_folder"(uuid, uuid, text) from public, anon;
grant execute on function "app_private"."save_star_folder"(uuid, uuid, text) to authenticated, service_role;

create or replace function "app_private"."remove_star_folder"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "app_private"."collection_star_folders" x
  where x."id" = remove_star_folder.id and x."user_id" = auth.uid();
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "app_private"."remove_star_folder"(uuid) from public, anon;
grant execute on function "app_private"."remove_star_folder"(uuid) to authenticated, service_role;

create or replace function "app_private"."move_star"(subject_type text, subject_id text, folder uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "app_private"."collection_favorites" x
  set "folder_id" = move_star.folder
  where x."user_id" = auth.uid()
    and x."subject_type" = move_star.subject_type
    and x."subject_id" = move_star.subject_id;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "app_private"."move_star"(text, text, uuid) from public, anon;
grant execute on function "app_private"."move_star"(text, text, uuid) to authenticated, service_role;


create table "app_private"."saved_items" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "note" text constraint bsb_saved_items_note_check check (length("note") <= 1000),
  "remind_at" timestamptz,
  "reminded_at" timestamptz,
  "completed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("user_id", "subject_type", "subject_id")
);
create index saved_items_user_idx on "app_private"."saved_items" ("user_id", "tenant_id", "created_at" desc, "id" desc);
create index saved_items_subject_idx on "app_private"."saved_items" ("subject_type", "subject_id");
create index saved_items_due_idx on "app_private"."saved_items" ("remind_at") where "reminded_at" is null and "completed_at" is null;
alter table "app_private"."saved_items" enable row level security;
revoke all on "app_private"."saved_items" from public, anon, authenticated;
grant select on "app_private"."saved_items" to authenticated;
grant all on "app_private"."saved_items" to service_role;

-- A collection is visible to its owner, its team's members or the whole
-- tenant. An entry is visible when its collection is and the caller can
-- read its record, so a shared list never shows a record to someone who
-- can't open it. Stars and saved items are the caller's own.
create policy bsb_subject_collections_read on "app_private"."subject_collections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))) and (
  ("scope" = 'user' and "owner_id" = (select auth.uid()))
  or ("scope" = 'team' and false)
  or "scope" = 'tenant'
));
create policy bsb_subject_collection_entries_read on "app_private"."subject_collection_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and exists (select 1 from "app_private"."subject_collections" c where c."id" = "collection_id")
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_collection_favorites_read on "app_private"."collection_favorites"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_saved_items_read on "app_private"."saved_items"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- A list of one subject type, owned by the caller (scope user), a team
-- they belong to, or the whole tenant. Shared scopes need collections.share.

create or replace function "app_private"."create_collection"(tenant uuid, subject_type text, name text, scope text, team text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_scope text := coalesce(create_collection.scope, 'user');
  v_name text := nullif(trim(create_collection.name), '');
  v_service boolean := auth.role() = 'service_role';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_scope not in ('user', 'team', 'tenant') then
    raise exception 'scope must be user, team or tenant' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if create_collection.subject_type is null or not (create_collection.subject_type = any ('{}'::text[])) then
    raise exception 'not a subject type in config.recordTypes' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_UNKNOWN';
  end if;
  if v_name is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  if not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.write'), false)) then
    raise exception 'not allowed to create collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'user' and auth.uid() is null then
    raise exception 'a personal collection needs a signed-in user' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_scope <> 'user' and not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.share'), false)) then
    raise exception 'not allowed to share collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'team' then
    if create_collection.team is null then
      raise exception 'a team collection needs a team' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    if not (v_service or false) then
      raise exception 'not a member of this team' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_create"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using create_collection.tenant, create_collection.subject_type, v_scope;
    end if;
  end;
  insert into "app_private"."subject_collections" ("tenant_id", "subject_type", "scope", "owner_id", "team_id", "name", "description", "created_by")
  values (create_collection.tenant, create_collection.subject_type, v_scope,
    case when v_scope = 'user' then auth.uid() end,
    case when v_scope = 'team' then create_collection.team end,
    v_name, nullif(trim(create_collection.description), ''), auth.uid())
  returning "id" into v_id;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "app_private"."subject_collections" x where x."id" = v_id);
end;
$$;
revoke execute on function "app_private"."create_collection"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "app_private"."create_collection"(uuid, text, text, text, text, text) to authenticated, service_role;

-- A null name keeps it; an empty description clears it, a null one keeps it.

create or replace function "app_private"."rename_collection"(collection uuid, name text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "app_private"."subject_collections" where "id" = rename_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if rename_collection.name is not null and nullif(trim(rename_collection.name), '') is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  update "app_private"."subject_collections" x set
    "name" = coalesce(trim(rename_collection.name), x."name"),
    "description" = case when rename_collection.description is null then x."description"
      else nullif(trim(rename_collection.description), '') end,
    "updated_at" = now()
  where x."id" = v_row."id";
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "app_private"."subject_collections" x where x."id" = v_row."id");
end;
$$;
revoke execute on function "app_private"."rename_collection"(uuid, text, text) from public, anon;
grant execute on function "app_private"."rename_collection"(uuid, text, text) to authenticated, service_role;

-- Archives a collection (archived true) or restores it. An archived
-- collection keeps its entries but takes no changes to them.
create or replace function "app_private"."archive_collection"(collection uuid, archived boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "app_private"."subject_collections" where "id" = archive_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  update "app_private"."subject_collections" x set
    "archived_at" = case when coalesce(archive_collection.archived, true) then coalesce(x."archived_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id";
  if coalesce(archive_collection.archived, true) and v_row."archived_at" is null then
    null;
  elsif not coalesce(archive_collection.archived, true) and v_row."archived_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."archive_collection"(uuid, boolean) from public, anon;
grant execute on function "app_private"."archive_collection"(uuid, boolean) to authenticated, service_role;

-- The collections the caller sees in a tenant, by name: every subject type
-- when subject_type is null, archived ones only with include_archived.
create or replace function "app_private"."list_collections"(tenant uuid, subject_type text, include_archived boolean)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "app_private"."subject_collections" x
  where x."tenant_id" = list_collections.tenant
    and (list_collections.subject_type is null or x."subject_type" = list_collections.subject_type)
    and (coalesce(list_collections.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "app_private"."list_collections"(uuid, text, boolean) from public, anon;
grant execute on function "app_private"."list_collections"(uuid, text, boolean) to authenticated, service_role;

-- The collections the caller sees as a keyset page, by name (ADR 1077). filters
-- is { subjectType, scope (each a value or a list), includeArchived (true),
-- search, sort (name, createdAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. Row security decides what is visible.
create or replace function "app_private"."page_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_collections.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('subjectType', 'scope') then
      raise exception 'facet is one of subjectType, scope' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'subjectType' then (x."subject_type")::text when 'scope' then (x."scope"::text)::text end) as v
      from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt') then
    raise exception 'sort is one of name, createdAt' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "app_private"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_collections"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller sees (row security decides), or null.
create or replace function "app_private"."get_collection"(collection uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at")
  from "app_private"."subject_collections" x
  where x."id" = get_collection.collection
$$;
revoke execute on function "app_private"."get_collection"(uuid) from public, anon;
grant execute on function "app_private"."get_collection"(uuid) to authenticated, service_role;

-- Adds records to the end of a collection, in the order given. Ids already
-- in it are skipped; one the caller can't read fails the whole call.
-- subject_type, when given, must be the collection's.
create or replace function "app_private"."create_collection_entries"(collection uuid, subject_ids text[], subject_type text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."subject_collections";
  v_id text;
  v_last text;
  v_rank text;
  v_added text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(create_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "app_private"."subject_collections" where "id" = create_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  if create_collection_entries.subject_type is not null and create_collection_entries.subject_type <> v_row."subject_type" then
    raise exception 'the collection holds another subject type' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_MISMATCH';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", create_collection_entries.subject_ids;
    end if;
  end;
  select max(e."rank") into v_last from "app_private"."subject_collection_entries" e where e."collection_id" = v_row."id";
  for v_id in
    select u.id from unnest(coalesce(create_collection_entries.subject_ids, '{}')) with ordinality u (id, n)
    where u.id is not null
    group by u.id order by min(u.n)
  loop
    if not false then
      raise exception 'a record is unknown or not readable in this organization' using errcode = '42501', hint = 'COLLECTION_SUBJECT_FORBIDDEN';
    end if;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "app_private"."subject_collection_entries" ("collection_id", "tenant_id", "subject_type", "subject_id", "rank", "added_by")
    values (v_row."id", v_row."tenant_id", v_row."subject_type", v_id, v_rank, auth.uid())
    on conflict ("collection_id", "subject_id") do nothing;
    if found then
      v_last := v_rank;
      v_added := v_added || v_id;
      null;
    end if;
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", v_added;
    end if;
  end;
  return jsonb_build_object('added', to_jsonb(v_added));
end;
$$;
revoke execute on function "app_private"."create_collection_entries"(uuid, text[], text) from public, anon;
grant execute on function "app_private"."create_collection_entries"(uuid, text[], text) to authenticated, service_role;

-- Removes the records the caller can read from a collection; returns how many.
create or replace function "app_private"."delete_collection_entries"(collection uuid, subject_ids text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."subject_collections";
  v_id text;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(delete_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "app_private"."subject_collections" where "id" = delete_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  for v_id in
    delete from "app_private"."subject_collection_entries" e
    where e."collection_id" = v_row."id"
      and e."subject_id" = any (coalesce(delete_collection_entries.subject_ids, '{}'))
      and (auth.role() = 'service_role' or "better_supabase"."can_subject"(e."subject_type", e."subject_id", 'read'))
    returning e."subject_id"
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."delete_collection_entries"(uuid, text[]) from public, anon;
grant execute on function "app_private"."delete_collection_entries"(uuid, text[]) to authenticated, service_role;

create or replace function "app_private"."rank_collection_entry"(collection uuid, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_collection_entry.rank is null or rank_collection_entry.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'COLLECTION_RANK_INVALID';
  end if;
  
  select * into v_row from "app_private"."subject_collections" where "id" = rank_collection_entry.collection;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  update "app_private"."subject_collection_entries" e set "rank" = rank_collection_entry.rank
  where e."collection_id" = v_row."id" and e."subject_id" = rank_collection_entry.subject_id;
  return found;
end;
$$;
revoke execute on function "app_private"."rank_collection_entry"(uuid, text, text) from public, anon;
grant execute on function "app_private"."rank_collection_entry"(uuid, text, text) to authenticated, service_role;

-- A page of a collection's entries in rank order, with each record's title
-- and URL. after_rank and after_id continue after the previous page's last
-- entry. Entries whose record the caller can't read are left out.
create or replace function "app_private"."collection_entries"(collection uuid, after_rank text, after_id text, page_size integer)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.rank, p.id), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'collectionId', e."collection_id",
      'subjectType', e."subject_type",
      'subjectId', e."subject_id",
      'rank', e."rank",
      'addedBy', e."added_by",
      'addedAt', e."added_at",
      'title', "better_supabase"."subject_title"(e."subject_type", e."subject_id"),
      'url', "better_supabase"."subject_url"(e."subject_type", e."subject_id")
    ) as value, e."rank" as rank, e."subject_id" collate "C" as id
    from "app_private"."subject_collection_entries" e
    where e."collection_id" = collection_entries.collection
      and (collection_entries.after_rank is null
        or (e."rank", e."subject_id" collate "C") > (collection_entries.after_rank collate "C", coalesce(collection_entries.after_id, '') collate "C"))
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_entries.page_size, 50), 1), 200)
  ) p
$$;
revoke execute on function "app_private"."collection_entries"(uuid, text, text, integer) from public, anon;
grant execute on function "app_private"."collection_entries"(uuid, text, text, integer) to authenticated, service_role;

-- The ids of a collection's records the caller can read, in rank order, at
-- most max_ids (default 500, up to 1000): a saved view's "in list" filter.
create or replace function "app_private"."collection_subject_ids"(collection uuid, max_ids integer)
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(array_agg(p.id order by p.rank, p.id), '{}')
  from (
    select e."subject_id" collate "C" as id, e."rank" as rank
    from "app_private"."subject_collection_entries" e
    where e."collection_id" = collection_subject_ids.collection
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_subject_ids.max_ids, 500), 1), 1000)
  ) p
$$;
revoke execute on function "app_private"."collection_subject_ids"(uuid, integer) from public, anon;
grant execute on function "app_private"."collection_subject_ids"(uuid, integer) to authenticated, service_role;

-- The active collections the caller sees that hold a record, by name.
create or replace function "app_private"."collections_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "app_private"."subject_collections" x
  join "app_private"."subject_collection_entries" e on e."collection_id" = x."id"
  where e."subject_type" = collections_of.subject_type
    and e."subject_id" = collections_of.subject_id
    and x."archived_at" is null
$$;
revoke execute on function "app_private"."collections_of"(text, text) from public, anon;
grant execute on function "app_private"."collections_of"(text, text) to authenticated, service_role;

-- Stars a record the caller can read, at the end of their favorites. A
-- record already starred keeps its place.
create or replace function "app_private"."star_subject"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'a star needs a signed-in user' using errcode = '22023', hint = 'FAVORITE_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', star_subject.tenant, 'collections.read'), false) then
    raise exception 'not allowed to star records' using errcode = '42501', hint = 'FAVORITE_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'FAVORITE_SUBJECT_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "app_private"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id
  ) then
    select max(f."rank") into v_last from "app_private"."collection_favorites" f
      where f."user_id" = v_user and f."tenant_id" = star_subject.tenant;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "app_private"."collection_favorites" ("user_id", "tenant_id", "subject_type", "subject_id", "rank")
    values (v_user, star_subject.tenant, star_subject.subject_type, star_subject.subject_id, v_rank)
    on conflict ("user_id", "subject_type", "subject_id") do nothing;
  end if;
  return (select jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") from "app_private"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id);
end;
$$;
revoke execute on function "app_private"."star_subject"(uuid, text, text) from public, anon;
grant execute on function "app_private"."star_subject"(uuid, text, text) to authenticated, service_role;

create or replace function "app_private"."unstar_subject"(subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "app_private"."collection_favorites" f
  where f."user_id" = auth.uid() and f."subject_type" = unstar_subject.subject_type and f."subject_id" = unstar_subject.subject_id;
  return found;
end;
$$;
revoke execute on function "app_private"."unstar_subject"(text, text) from public, anon;
grant execute on function "app_private"."unstar_subject"(text, text) to authenticated, service_role;

create or replace function "app_private"."rank_star"(subject_type text, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_star.rank is null or rank_star.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'FAVORITE_RANK_INVALID';
  end if;
  update "app_private"."collection_favorites" f set "rank" = rank_star.rank
  where f."user_id" = auth.uid() and f."subject_type" = rank_star.subject_type and f."subject_id" = rank_star.subject_id;
  return found;
end;
$$;
revoke execute on function "app_private"."rank_star"(text, text, text) from public, anon;
grant execute on function "app_private"."rank_star"(text, text, text) to authenticated, service_role;

-- The caller's stars in a tenant in sidebar order, with each record's title
-- and URL: every subject type when subject_type is null.
create or replace function "app_private"."starred_subjects"(tenant uuid, subject_type text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") || jsonb_build_object(
      'title', "better_supabase"."subject_title"(f."subject_type", f."subject_id"),
      'url', "better_supabase"."subject_url"(f."subject_type", f."subject_id"))
    order by f."rank", f."subject_type", f."subject_id" collate "C"), '[]'::jsonb)
  from "app_private"."collection_favorites" f
  where f."user_id" = (select auth.uid())
    and f."tenant_id" = starred_subjects.tenant
    and (starred_subjects.subject_type is null or f."subject_type" = starred_subjects.subject_type)
$$;
revoke execute on function "app_private"."starred_subjects"(uuid, text) from public, anon;
grant execute on function "app_private"."starred_subjects"(uuid, text) to authenticated, service_role;

-- Saves a record the caller can read for later. Saving it again replaces the
-- note and reminder and reopens a completed item.
create or replace function "app_private"."upsert_for_later"(tenant uuid, subject_type text, subject_id text, note text default null, remind_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_note text := nullif(btrim(upsert_for_later.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'saving for later needs a signed-in user' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_for_later.tenant, 'collections.read'), false) then
    raise exception 'not allowed to save records' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'SAVED_ITEM_SUBJECT_FORBIDDEN';
  end if;
  if length(v_note) > 1000 then
    raise exception 'a note holds at most 1000 characters' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if upsert_for_later.remind_at is not null and upsert_for_later.remind_at <= now() then
    raise exception 'the reminder time must be in the future' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  insert into "app_private"."saved_items" ("user_id", "tenant_id", "subject_type", "subject_id", "note", "remind_at")
  values (v_user, upsert_for_later.tenant, upsert_for_later.subject_type, upsert_for_later.subject_id, v_note, upsert_for_later.remind_at)
  on conflict ("user_id", "subject_type", "subject_id") do update
    set "note" = excluded."note",
      "remind_at" = excluded."remind_at",
      "reminded_at" = null,
      "completed_at" = null;
  return (select jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") from "app_private"."saved_items" s
    where s."user_id" = v_user and s."subject_type" = upsert_for_later.subject_type and s."subject_id" = upsert_for_later.subject_id);
end;
$$;
revoke execute on function "app_private"."upsert_for_later"(uuid, text, text, text, timestamptz) from public, anon;
grant execute on function "app_private"."upsert_for_later"(uuid, text, text, text, timestamptz) to authenticated, service_role;

-- Marks one of the caller's saved items completed, or open again with
-- completed false.
create or replace function "app_private"."complete_saved_item"(item uuid, completed boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "app_private"."saved_items" s
    set "completed_at" = case when complete_saved_item.completed then coalesce(s."completed_at", now()) end
    where s."id" = complete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "app_private"."complete_saved_item"(uuid, boolean) from public, anon;
grant execute on function "app_private"."complete_saved_item"(uuid, boolean) to authenticated, service_role;

create or replace function "app_private"."delete_saved_item"(item uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "app_private"."saved_items" s
    where s."id" = delete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "app_private"."delete_saved_item"(uuid) from public, anon;
grant execute on function "app_private"."delete_saved_item"(uuid) to authenticated, service_role;

-- The caller's saved items in a tenant, the newest first, with each record's
-- title and URL: the open ones, or the completed ones with completed true.
create or replace function "app_private"."list_saved_items"(tenant uuid, completed boolean default false, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(item order by created_at desc, id desc), '[]'::jsonb)
  from (
    select s."created_at" as created_at, s."id" as id, jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") || jsonb_build_object(
        'title', "better_supabase"."subject_title"(s."subject_type", s."subject_id"),
        'url', "better_supabase"."subject_url"(s."subject_type", s."subject_id")) as item
    from "app_private"."saved_items" s
    where s."user_id" = (select auth.uid())
      and s."tenant_id" = list_saved_items.tenant
      and (s."completed_at" is not null) = coalesce(list_saved_items.completed, false)
      and (list_saved_items.before is null
        or (s."created_at", s."id") < (list_saved_items.before, coalesce(list_saved_items.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
    order by s."created_at" desc, s."id" desc
    limit least(greatest(coalesce(list_saved_items.max_rows, 50), 1), 200)
  ) page
$$;
revoke execute on function "app_private"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) from public, anon;
grant execute on function "app_private"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) to authenticated, service_role;

-- Service role. Claims the open saved items whose reminder time has passed,
-- records saved_item.reminded for each and returns them. A claimed item is not
-- returned again until it is saved with a new reminder.
create or replace function "app_private"."remind_due_saved_items"(max_rows integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."saved_items"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not auth.role() = 'service_role' then
    raise exception 'only the service role sends saved item reminders' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  for v_row in
    update "app_private"."saved_items" s set "reminded_at" = now()
    where s."id" in (
      select d."id" from "app_private"."saved_items" d
      where d."remind_at" <= now() and d."reminded_at" is null and d."completed_at" is null
      order by d."remind_at", d."id"
      limit least(greatest(coalesce(remind_due_saved_items.max_rows, 100), 1), 500)
      for update skip locked
    )
    returning s.*
  loop
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', v_row."id",
      'organizationId', v_row."tenant_id",
      'userId', v_row."user_id",
      'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id",
      'note', v_row."note",
      'remindAt', v_row."remind_at",
      'remindedAt', v_row."reminded_at",
      'completedAt', v_row."completed_at",
      'createdAt', v_row."created_at"));
  end loop;
  return v_out;
end;
$$;
revoke execute on function "app_private"."remind_due_saved_items"(integer) from public, anon, authenticated;
grant execute on function "app_private"."remind_due_saved_items"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."subject_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."subject_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."subject_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."subject_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."subject_collection_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."subject_collection_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."subject_collection_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."subject_collection_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."collection_favorites" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."collection_favorites" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."collection_favorites" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."collection_favorites" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."saved_items" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."saved_items" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."saved_items" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."saved_items" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "subject_collection_entries_tenant_idx" on "app_private"."subject_collection_entries" ("tenant_id");
create index "collection_favorites_tenant_idx" on "app_private"."collection_favorites" ("tenant_id");
create index "saved_items_tenant_idx" on "app_private"."saved_items" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."subject_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block-data collections
-- @bsb-hash sha256:5cfc756ef45516c641430f0bc9a3e1bbf70862c367e4ff02a7bddb4e6079f24f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('collections', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block collections@3 managed
-- @bsb-hash sha256:9054e23230ea59815ddc4756a4c76975de0aa05f6df770dc6cb46f2d34b3747c
-- Favorites (a member's ranked stars on any registered record), lists (named, static collections of one subject type owned by a user, a team or the organization) and saved items (a member's records to come back to, with a note and a reminder), with entries hidden unless the caller can read their record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Favorites (a member's starred records, ranked for a sidebar), lists (named,
-- static collections of one subject type) and saved items (a member's records
-- to come back to, with a reminder) on config.recordTypes records.

create table "better_supabase"."subject_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "scope" text not null default 'user' constraint bsb_subject_collections_scope_check check ("scope" in ('user', 'team', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "name" text not null constraint bsb_subject_collections_name_check check (length("name") >= 1 and length("name") <= 120),
  "description" text constraint bsb_subject_collections_description_check check (length("description") <= 2000),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_subject_collections_check check ("scope" <> 'user' or "owner_id" is not null),
  constraint bsb_subject_collections_check1 check ("scope" <> 'team' or "team_id" is not null)
);
create index subject_collections_tenant_type_idx on "better_supabase"."subject_collections" ("tenant_id", "subject_type", lower("name"));
create index subject_collections_owner_idx on "better_supabase"."subject_collections" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."subject_collections" enable row level security;
revoke all on "better_supabase"."subject_collections" from public, anon, authenticated;
grant select on "better_supabase"."subject_collections" to authenticated;
grant all on "better_supabase"."subject_collections" to service_role;

create table "better_supabase"."subject_collection_entries" (
  "collection_id" uuid not null references "better_supabase"."subject_collections" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "added_by" uuid,
  "added_at" timestamptz not null default now(),
  primary key ("collection_id", "subject_id")
);
create index subject_collection_entries_rank_idx on "better_supabase"."subject_collection_entries" ("collection_id", "rank", "subject_id");
create index subject_collection_entries_subject_idx on "better_supabase"."subject_collection_entries" ("subject_type", "subject_id");
alter table "better_supabase"."subject_collection_entries" enable row level security;
revoke all on "better_supabase"."subject_collection_entries" from public, anon, authenticated;
grant select on "better_supabase"."subject_collection_entries" to authenticated;
grant all on "better_supabase"."subject_collection_entries" to service_role;

create table "better_supabase"."collection_favorites" (
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "created_at" timestamptz not null default now(),
  primary key ("user_id", "subject_type", "subject_id")
);
create index "collection_favorites_user_rank_idx" on "better_supabase"."collection_favorites" ("user_id", "tenant_id", "rank");
create index "collection_favorites_subject_idx" on "better_supabase"."collection_favorites" ("subject_type", "subject_id");
alter table "better_supabase"."collection_favorites" enable row level security;
revoke all on "better_supabase"."collection_favorites" from public, anon, authenticated;
grant select on "better_supabase"."collection_favorites" to authenticated;
grant all on "better_supabase"."collection_favorites" to service_role;

create table "better_supabase"."collection_star_folders" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_collection_star_folders_name_check check (length("name") >= 1 and length("name") <= 120),
  "rank" text collate "C" not null default 'V'
);
alter table "better_supabase"."collection_star_folders" enable row level security;
alter table "better_supabase"."collection_favorites" add column "folder_id" uuid references "better_supabase"."collection_star_folders" ("id") on delete set null;
create index "collection_star_folders_user_idx" on "better_supabase"."collection_star_folders" ("user_id");
create index "collection_favorites_folder_idx" on "better_supabase"."collection_favorites" ("folder_id") where "folder_id" is not null;

create or replace function "better_supabase"."save_star_folder"(tenant uuid, id uuid, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."collection_star_folders";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if save_star_folder.id is null then
    insert into "better_supabase"."collection_star_folders" ("user_id", "tenant_id", "name")
    values (auth.uid(), save_star_folder.tenant, save_star_folder.name)
    returning * into v_row;
  else
    update "better_supabase"."collection_star_folders" x
    set "name" = save_star_folder.name
    where x."id" = save_star_folder.id and x."user_id" = auth.uid()
    returning * into v_row;
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_star_folder"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_star_folders" x
  where x."id" = remove_star_folder.id and x."user_id" = auth.uid();
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."remove_star_folder"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_star_folder"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."move_star"(subject_type text, subject_id text, folder uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."collection_favorites" x
  set "folder_id" = move_star.folder
  where x."user_id" = auth.uid()
    and x."subject_type" = move_star.subject_type
    and x."subject_id" = move_star.subject_id;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."move_star"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."move_star"(text, text, uuid) to authenticated, service_role;


create table "better_supabase"."saved_items" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "note" text constraint bsb_saved_items_note_check check (length("note") <= 1000),
  "remind_at" timestamptz,
  "reminded_at" timestamptz,
  "completed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("user_id", "subject_type", "subject_id")
);
create index saved_items_user_idx on "better_supabase"."saved_items" ("user_id", "tenant_id", "created_at" desc, "id" desc);
create index saved_items_subject_idx on "better_supabase"."saved_items" ("subject_type", "subject_id");
create index saved_items_due_idx on "better_supabase"."saved_items" ("remind_at") where "reminded_at" is null and "completed_at" is null;
alter table "better_supabase"."saved_items" enable row level security;
revoke all on "better_supabase"."saved_items" from public, anon, authenticated;
grant select on "better_supabase"."saved_items" to authenticated;
grant all on "better_supabase"."saved_items" to service_role;

-- A collection is visible to its owner, its team's members or the whole
-- tenant. An entry is visible when its collection is and the caller can
-- read its record, so a shared list never shows a record to someone who
-- can't open it. Stars and saved items are the caller's own.
create policy bsb_subject_collections_read on "better_supabase"."subject_collections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))) and (
  ("scope" = 'user' and "owner_id" = (select auth.uid()))
  or ("scope" = 'team' and false)
  or "scope" = 'tenant'
));
create policy bsb_subject_collection_entries_read on "better_supabase"."subject_collection_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and exists (select 1 from "better_supabase"."subject_collections" c where c."id" = "collection_id")
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_collection_favorites_read on "better_supabase"."collection_favorites"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_saved_items_read on "better_supabase"."saved_items"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- A list of one subject type, owned by the caller (scope user), a team
-- they belong to, or the whole tenant. Shared scopes need collections.share.

create or replace function "better_supabase"."create_collection"(tenant uuid, subject_type text, name text, scope text, team text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_scope text := coalesce(create_collection.scope, 'user');
  v_name text := nullif(trim(create_collection.name), '');
  v_service boolean := auth.role() = 'service_role';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_scope not in ('user', 'team', 'tenant') then
    raise exception 'scope must be user, team or tenant' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if create_collection.subject_type is null or not (create_collection.subject_type = any ('{}'::text[])) then
    raise exception 'not a subject type in config.recordTypes' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_UNKNOWN';
  end if;
  if v_name is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  if not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.write'), false)) then
    raise exception 'not allowed to create collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'user' and auth.uid() is null then
    raise exception 'a personal collection needs a signed-in user' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_scope <> 'user' and not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.share'), false)) then
    raise exception 'not allowed to share collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'team' then
    if create_collection.team is null then
      raise exception 'a team collection needs a team' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    if not (v_service or false) then
      raise exception 'not a member of this team' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_create"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using create_collection.tenant, create_collection.subject_type, v_scope;
    end if;
  end;
  insert into "better_supabase"."subject_collections" ("tenant_id", "subject_type", "scope", "owner_id", "team_id", "name", "description", "created_by")
  values (create_collection.tenant, create_collection.subject_type, v_scope,
    case when v_scope = 'user' then auth.uid() end,
    case when v_scope = 'team' then create_collection.team end,
    v_name, nullif(trim(create_collection.description), ''), auth.uid())
  returning "id" into v_id;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_id);
end;
$$;
revoke execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) to authenticated, service_role;

-- A null name keeps it; an empty description clears it, a null one keeps it.

create or replace function "better_supabase"."rename_collection"(collection uuid, name text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rename_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if rename_collection.name is not null and nullif(trim(rename_collection.name), '') is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  update "better_supabase"."subject_collections" x set
    "name" = coalesce(trim(rename_collection.name), x."name"),
    "description" = case when rename_collection.description is null then x."description"
      else nullif(trim(rename_collection.description), '') end,
    "updated_at" = now()
  where x."id" = v_row."id";
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_row."id");
end;
$$;
revoke execute on function "better_supabase"."rename_collection"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rename_collection"(uuid, text, text) to authenticated, service_role;

-- Archives a collection (archived true) or restores it. An archived
-- collection keeps its entries but takes no changes to them.
create or replace function "better_supabase"."archive_collection"(collection uuid, archived boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = archive_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  update "better_supabase"."subject_collections" x set
    "archived_at" = case when coalesce(archive_collection.archived, true) then coalesce(x."archived_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id";
  if coalesce(archive_collection.archived, true) and v_row."archived_at" is null then
    null;
  elsif not coalesce(archive_collection.archived, true) and v_row."archived_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."archive_collection"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_collection"(uuid, boolean) to authenticated, service_role;

-- The collections the caller sees in a tenant, by name: every subject type
-- when subject_type is null, archived ones only with include_archived.
create or replace function "better_supabase"."list_collections"(tenant uuid, subject_type text, include_archived boolean)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  where x."tenant_id" = list_collections.tenant
    and (list_collections.subject_type is null or x."subject_type" = list_collections.subject_type)
    and (coalesce(list_collections.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_collections"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_collections"(uuid, text, boolean) to authenticated, service_role;

-- The collections the caller sees as a keyset page, by name (ADR 1077). filters
-- is { subjectType, scope (each a value or a list), includeArchived (true),
-- search, sort (name, createdAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. Row security decides what is visible.
create or replace function "better_supabase"."page_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_collections.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('subjectType', 'scope') then
      raise exception 'facet is one of subjectType, scope' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'subjectType' then (x."subject_type")::text when 'scope' then (x."scope"::text)::text end) as v
      from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt') then
    raise exception 'sort is one of name, createdAt' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller sees (row security decides), or null.
create or replace function "better_supabase"."get_collection"(collection uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at")
  from "better_supabase"."subject_collections" x
  where x."id" = get_collection.collection
$$;
revoke execute on function "better_supabase"."get_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_collection"(uuid) to authenticated, service_role;

-- Adds records to the end of a collection, in the order given. Ids already
-- in it are skipped; one the caller can't read fails the whole call.
-- subject_type, when given, must be the collection's.
create or replace function "better_supabase"."create_collection_entries"(collection uuid, subject_ids text[], subject_type text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_last text;
  v_rank text;
  v_added text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(create_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = create_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  if create_collection_entries.subject_type is not null and create_collection_entries.subject_type <> v_row."subject_type" then
    raise exception 'the collection holds another subject type' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_MISMATCH';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", create_collection_entries.subject_ids;
    end if;
  end;
  select max(e."rank") into v_last from "better_supabase"."subject_collection_entries" e where e."collection_id" = v_row."id";
  for v_id in
    select u.id from unnest(coalesce(create_collection_entries.subject_ids, '{}')) with ordinality u (id, n)
    where u.id is not null
    group by u.id order by min(u.n)
  loop
    if not false then
      raise exception 'a record is unknown or not readable in this organization' using errcode = '42501', hint = 'COLLECTION_SUBJECT_FORBIDDEN';
    end if;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."subject_collection_entries" ("collection_id", "tenant_id", "subject_type", "subject_id", "rank", "added_by")
    values (v_row."id", v_row."tenant_id", v_row."subject_type", v_id, v_rank, auth.uid())
    on conflict ("collection_id", "subject_id") do nothing;
    if found then
      v_last := v_rank;
      v_added := v_added || v_id;
      null;
    end if;
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", v_added;
    end if;
  end;
  return jsonb_build_object('added', to_jsonb(v_added));
end;
$$;
revoke execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) from public, anon;
grant execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) to authenticated, service_role;

-- Removes the records the caller can read from a collection; returns how many.
create or replace function "better_supabase"."delete_collection_entries"(collection uuid, subject_ids text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(delete_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = delete_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  for v_id in
    delete from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = v_row."id"
      and e."subject_id" = any (coalesce(delete_collection_entries.subject_ids, '{}'))
      and (auth.role() = 'service_role' or "better_supabase"."can_subject"(e."subject_type", e."subject_id", 'read'))
    returning e."subject_id"
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) to authenticated, service_role;

create or replace function "better_supabase"."rank_collection_entry"(collection uuid, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_collection_entry.rank is null or rank_collection_entry.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'COLLECTION_RANK_INVALID';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rank_collection_entry.collection;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  update "better_supabase"."subject_collection_entries" e set "rank" = rank_collection_entry.rank
  where e."collection_id" = v_row."id" and e."subject_id" = rank_collection_entry.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) to authenticated, service_role;

-- A page of a collection's entries in rank order, with each record's title
-- and URL. after_rank and after_id continue after the previous page's last
-- entry. Entries whose record the caller can't read are left out.
create or replace function "better_supabase"."collection_entries"(collection uuid, after_rank text, after_id text, page_size integer)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.rank, p.id), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'collectionId', e."collection_id",
      'subjectType', e."subject_type",
      'subjectId', e."subject_id",
      'rank', e."rank",
      'addedBy', e."added_by",
      'addedAt', e."added_at",
      'title', "better_supabase"."subject_title"(e."subject_type", e."subject_id"),
      'url', "better_supabase"."subject_url"(e."subject_type", e."subject_id")
    ) as value, e."rank" as rank, e."subject_id" collate "C" as id
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_entries.collection
      and (collection_entries.after_rank is null
        or (e."rank", e."subject_id" collate "C") > (collection_entries.after_rank collate "C", coalesce(collection_entries.after_id, '') collate "C"))
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_entries.page_size, 50), 1), 200)
  ) p
$$;
revoke execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) to authenticated, service_role;

-- The ids of a collection's records the caller can read, in rank order, at
-- most max_ids (default 500, up to 1000): a saved view's "in list" filter.
create or replace function "better_supabase"."collection_subject_ids"(collection uuid, max_ids integer)
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(array_agg(p.id order by p.rank, p.id), '{}')
  from (
    select e."subject_id" collate "C" as id, e."rank" as rank
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_subject_ids.collection
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_subject_ids.max_ids, 500), 1), 1000)
  ) p
$$;
revoke execute on function "better_supabase"."collection_subject_ids"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."collection_subject_ids"(uuid, integer) to authenticated, service_role;

-- The active collections the caller sees that hold a record, by name.
create or replace function "better_supabase"."collections_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  join "better_supabase"."subject_collection_entries" e on e."collection_id" = x."id"
  where e."subject_type" = collections_of.subject_type
    and e."subject_id" = collections_of.subject_id
    and x."archived_at" is null
$$;
revoke execute on function "better_supabase"."collections_of"(text, text) from public, anon;
grant execute on function "better_supabase"."collections_of"(text, text) to authenticated, service_role;

-- Stars a record the caller can read, at the end of their favorites. A
-- record already starred keeps its place.
create or replace function "better_supabase"."star_subject"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'a star needs a signed-in user' using errcode = '22023', hint = 'FAVORITE_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', star_subject.tenant, 'collections.read'), false) then
    raise exception 'not allowed to star records' using errcode = '42501', hint = 'FAVORITE_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'FAVORITE_SUBJECT_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id
  ) then
    select max(f."rank") into v_last from "better_supabase"."collection_favorites" f
      where f."user_id" = v_user and f."tenant_id" = star_subject.tenant;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."collection_favorites" ("user_id", "tenant_id", "subject_type", "subject_id", "rank")
    values (v_user, star_subject.tenant, star_subject.subject_type, star_subject.subject_id, v_rank)
    on conflict ("user_id", "subject_type", "subject_id") do nothing;
  end if;
  return (select jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id);
end;
$$;
revoke execute on function "better_supabase"."star_subject"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."star_subject"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."unstar_subject"(subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_favorites" f
  where f."user_id" = auth.uid() and f."subject_type" = unstar_subject.subject_type and f."subject_id" = unstar_subject.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."unstar_subject"(text, text) from public, anon;
grant execute on function "better_supabase"."unstar_subject"(text, text) to authenticated, service_role;

create or replace function "better_supabase"."rank_star"(subject_type text, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_star.rank is null or rank_star.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'FAVORITE_RANK_INVALID';
  end if;
  update "better_supabase"."collection_favorites" f set "rank" = rank_star.rank
  where f."user_id" = auth.uid() and f."subject_type" = rank_star.subject_type and f."subject_id" = rank_star.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_star"(text, text, text) from public, anon;
grant execute on function "better_supabase"."rank_star"(text, text, text) to authenticated, service_role;

-- The caller's stars in a tenant in sidebar order, with each record's title
-- and URL: every subject type when subject_type is null.
create or replace function "better_supabase"."starred_subjects"(tenant uuid, subject_type text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") || jsonb_build_object(
      'title', "better_supabase"."subject_title"(f."subject_type", f."subject_id"),
      'url', "better_supabase"."subject_url"(f."subject_type", f."subject_id"))
    order by f."rank", f."subject_type", f."subject_id" collate "C"), '[]'::jsonb)
  from "better_supabase"."collection_favorites" f
  where f."user_id" = (select auth.uid())
    and f."tenant_id" = starred_subjects.tenant
    and (starred_subjects.subject_type is null or f."subject_type" = starred_subjects.subject_type)
$$;
revoke execute on function "better_supabase"."starred_subjects"(uuid, text) from public, anon;
grant execute on function "better_supabase"."starred_subjects"(uuid, text) to authenticated, service_role;

-- Saves a record the caller can read for later. Saving it again replaces the
-- note and reminder and reopens a completed item.
create or replace function "better_supabase"."upsert_for_later"(tenant uuid, subject_type text, subject_id text, note text default null, remind_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_note text := nullif(btrim(upsert_for_later.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'saving for later needs a signed-in user' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_for_later.tenant, 'collections.read'), false) then
    raise exception 'not allowed to save records' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'SAVED_ITEM_SUBJECT_FORBIDDEN';
  end if;
  if length(v_note) > 1000 then
    raise exception 'a note holds at most 1000 characters' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if upsert_for_later.remind_at is not null and upsert_for_later.remind_at <= now() then
    raise exception 'the reminder time must be in the future' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  insert into "better_supabase"."saved_items" ("user_id", "tenant_id", "subject_type", "subject_id", "note", "remind_at")
  values (v_user, upsert_for_later.tenant, upsert_for_later.subject_type, upsert_for_later.subject_id, v_note, upsert_for_later.remind_at)
  on conflict ("user_id", "subject_type", "subject_id") do update
    set "note" = excluded."note",
      "remind_at" = excluded."remind_at",
      "reminded_at" = null,
      "completed_at" = null;
  return (select jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") from "better_supabase"."saved_items" s
    where s."user_id" = v_user and s."subject_type" = upsert_for_later.subject_type and s."subject_id" = upsert_for_later.subject_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) to authenticated, service_role;

-- Marks one of the caller's saved items completed, or open again with
-- completed false.
create or replace function "better_supabase"."complete_saved_item"(item uuid, completed boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."saved_items" s
    set "completed_at" = case when complete_saved_item.completed then coalesce(s."completed_at", now()) end
    where s."id" = complete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_saved_item"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."complete_saved_item"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."delete_saved_item"(item uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."saved_items" s
    where s."id" = delete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."delete_saved_item"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_saved_item"(uuid) to authenticated, service_role;

-- The caller's saved items in a tenant, the newest first, with each record's
-- title and URL: the open ones, or the completed ones with completed true.
create or replace function "better_supabase"."list_saved_items"(tenant uuid, completed boolean default false, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(item order by created_at desc, id desc), '[]'::jsonb)
  from (
    select s."created_at" as created_at, s."id" as id, jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") || jsonb_build_object(
        'title', "better_supabase"."subject_title"(s."subject_type", s."subject_id"),
        'url', "better_supabase"."subject_url"(s."subject_type", s."subject_id")) as item
    from "better_supabase"."saved_items" s
    where s."user_id" = (select auth.uid())
      and s."tenant_id" = list_saved_items.tenant
      and (s."completed_at" is not null) = coalesce(list_saved_items.completed, false)
      and (list_saved_items.before is null
        or (s."created_at", s."id") < (list_saved_items.before, coalesce(list_saved_items.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
    order by s."created_at" desc, s."id" desc
    limit least(greatest(coalesce(list_saved_items.max_rows, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) to authenticated, service_role;

-- Service role. Claims the open saved items whose reminder time has passed,
-- records saved_item.reminded for each and returns them. A claimed item is not
-- returned again until it is saved with a new reminder.
create or replace function "better_supabase"."remind_due_saved_items"(max_rows integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."saved_items"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not auth.role() = 'service_role' then
    raise exception 'only the service role sends saved item reminders' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."saved_items" s set "reminded_at" = now()
    where s."id" in (
      select d."id" from "better_supabase"."saved_items" d
      where d."remind_at" <= now() and d."reminded_at" is null and d."completed_at" is null
      order by d."remind_at", d."id"
      limit least(greatest(coalesce(remind_due_saved_items.max_rows, 100), 1), 500)
      for update skip locked
    )
    returning s.*
  loop
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', v_row."id",
      'organizationId', v_row."tenant_id",
      'userId', v_row."user_id",
      'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id",
      'note', v_row."note",
      'remindAt', v_row."remind_at",
      'remindedAt', v_row."reminded_at",
      'completedAt', v_row."completed_at",
      'createdAt', v_row."created_at"));
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."remind_due_saved_items"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."remind_due_saved_items"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."subject_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."subject_collection_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collection_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collection_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collection_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."collection_favorites" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."collection_favorites" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."collection_favorites" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."collection_favorites" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."saved_items" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."saved_items" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."saved_items" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."saved_items" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "subject_collection_entries_tenant_idx" on "better_supabase"."subject_collection_entries" ("tenant_id");
create index "collection_favorites_tenant_idx" on "better_supabase"."collection_favorites" ("tenant_id");
create index "saved_items_tenant_idx" on "better_supabase"."saved_items" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."subject_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.collections.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."save_star_folder"(tenant uuid, id uuid, name text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_star_folder"($1, $2, $3) $$;
revoke execute on function "api"."save_star_folder"(uuid, uuid, text) from public, anon;
grant execute on function "api"."save_star_folder"(uuid, uuid, text) to authenticated, service_role;

create or replace function "api"."remove_star_folder"(id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."remove_star_folder"($1) $$;
revoke execute on function "api"."remove_star_folder"(uuid) from public, anon;
grant execute on function "api"."remove_star_folder"(uuid) to authenticated, service_role;

create or replace function "api"."move_star"(subject_type text, subject_id text, folder uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."move_star"($1, $2, $3) $$;
revoke execute on function "api"."move_star"(text, text, uuid) from public, anon;
grant execute on function "api"."move_star"(text, text, uuid) to authenticated, service_role;

create or replace function "api"."create_collection"(tenant uuid, subject_type text, name text, scope text, team text, description text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_collection"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."create_collection"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "api"."create_collection"(uuid, text, text, text, text, text) to authenticated, service_role;

create or replace function "api"."rename_collection"(collection uuid, name text, description text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."rename_collection"($1, $2, $3) $$;
revoke execute on function "api"."rename_collection"(uuid, text, text) from public, anon;
grant execute on function "api"."rename_collection"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."archive_collection"(collection uuid, archived boolean)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_collection"($1, $2) $$;
revoke execute on function "api"."archive_collection"(uuid, boolean) from public, anon;
grant execute on function "api"."archive_collection"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."list_collections"(tenant uuid, subject_type text, include_archived boolean)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_collections"($1, $2, $3) $$;
revoke execute on function "api"."list_collections"(uuid, text, boolean) from public, anon;
grant execute on function "api"."list_collections"(uuid, text, boolean) to authenticated, service_role;

create or replace function "api"."page_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_collections"($1, $2) $$;
revoke execute on function "api"."page_collections"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_collections"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_collection"(collection uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_collection"($1) $$;
revoke execute on function "api"."get_collection"(uuid) from public, anon;
grant execute on function "api"."get_collection"(uuid) to authenticated, service_role;

create or replace function "api"."create_collection_entries"(collection uuid, subject_ids text[], subject_type text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_collection_entries"($1, $2, $3) $$;
revoke execute on function "api"."create_collection_entries"(uuid, text[], text) from public, anon;
grant execute on function "api"."create_collection_entries"(uuid, text[], text) to authenticated, service_role;

create or replace function "api"."delete_collection_entries"(collection uuid, subject_ids text[])
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_collection_entries"($1, $2) $$;
revoke execute on function "api"."delete_collection_entries"(uuid, text[]) from public, anon;
grant execute on function "api"."delete_collection_entries"(uuid, text[]) to authenticated, service_role;

create or replace function "api"."rank_collection_entry"(collection uuid, subject_id text, rank text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."rank_collection_entry"($1, $2, $3) $$;
revoke execute on function "api"."rank_collection_entry"(uuid, text, text) from public, anon;
grant execute on function "api"."rank_collection_entry"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."collection_entries"(collection uuid, after_rank text, after_id text, page_size integer)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."collection_entries"($1, $2, $3, $4) $$;
revoke execute on function "api"."collection_entries"(uuid, text, text, integer) from public, anon;
grant execute on function "api"."collection_entries"(uuid, text, text, integer) to authenticated, service_role;

create or replace function "api"."collection_subject_ids"(collection uuid, max_ids integer)
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."collection_subject_ids"($1, $2) $$;
revoke execute on function "api"."collection_subject_ids"(uuid, integer) from public, anon;
grant execute on function "api"."collection_subject_ids"(uuid, integer) to authenticated, service_role;

create or replace function "api"."collections_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."collections_of"($1, $2) $$;
revoke execute on function "api"."collections_of"(text, text) from public, anon;
grant execute on function "api"."collections_of"(text, text) to authenticated, service_role;

create or replace function "api"."star_subject"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."star_subject"($1, $2, $3) $$;
revoke execute on function "api"."star_subject"(uuid, text, text) from public, anon;
grant execute on function "api"."star_subject"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."unstar_subject"(subject_type text, subject_id text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."unstar_subject"($1, $2) $$;
revoke execute on function "api"."unstar_subject"(text, text) from public, anon;
grant execute on function "api"."unstar_subject"(text, text) to authenticated, service_role;

create or replace function "api"."rank_star"(subject_type text, subject_id text, rank text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."rank_star"($1, $2, $3) $$;
revoke execute on function "api"."rank_star"(text, text, text) from public, anon;
grant execute on function "api"."rank_star"(text, text, text) to authenticated, service_role;

create or replace function "api"."starred_subjects"(tenant uuid, subject_type text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."starred_subjects"($1, $2) $$;
revoke execute on function "api"."starred_subjects"(uuid, text) from public, anon;
grant execute on function "api"."starred_subjects"(uuid, text) to authenticated, service_role;

create or replace function "api"."upsert_for_later"(tenant uuid, subject_type text, subject_id text, note text default null, remind_at timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_for_later"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."upsert_for_later"(uuid, text, text, text, timestamptz) from public, anon;
grant execute on function "api"."upsert_for_later"(uuid, text, text, text, timestamptz) to authenticated, service_role;

create or replace function "api"."complete_saved_item"(item uuid, completed boolean default true)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_saved_item"($1, $2) $$;
revoke execute on function "api"."complete_saved_item"(uuid, boolean) from public, anon;
grant execute on function "api"."complete_saved_item"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."delete_saved_item"(item uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_saved_item"($1) $$;
revoke execute on function "api"."delete_saved_item"(uuid) from public, anon;
grant execute on function "api"."delete_saved_item"(uuid) to authenticated, service_role;

create or replace function "api"."list_saved_items"(tenant uuid, completed boolean default false, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_saved_items"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) from public, anon;
grant execute on function "api"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) to authenticated, service_role;

create or replace function "api"."remind_due_saved_items"(max_rows integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."remind_due_saved_items"($1) $$;
revoke execute on function "api"."remind_due_saved_items"(integer) from public, anon, authenticated;
grant execute on function "api"."remind_due_saved_items"(integer) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block-data collections
-- @bsb-hash sha256:5cfc756ef45516c641430f0bc9a3e1bbf70862c367e4ff02a7bddb4e6079f24f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('collections', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block collections@3 managed
-- @bsb-hash sha256:f0d2012f408933a103353884cfe29396af0bd9b2a00479b28d3c267a128e798b
-- Favorites (a member's ranked stars on any registered record), lists (named, static collections of one subject type owned by a user, a team or the organization) and saved items (a member's records to come back to, with a note and a reminder), with entries hidden unless the caller can read their record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Favorites (a member's starred records, ranked for a sidebar), lists (named,
-- static collections of one subject type) and saved items (a member's records
-- to come back to, with a reminder) on config.recordTypes records.

-- better_supabase.subject_collections is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."subject_collections" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."subject_collections" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."subject_collections" add column if not exists "subject_type" text;
alter table "better_supabase"."subject_collections" add column if not exists "scope" text not null default 'user' constraint bsb_subject_collections_scope_check check ("scope" in ('user', 'team', 'tenant'));
alter table "better_supabase"."subject_collections" add column if not exists "owner_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."subject_collections" add column if not exists "team_id" text;
alter table "better_supabase"."subject_collections" add column if not exists "name" text constraint bsb_subject_collections_name_check check (length("name") >= 1 and length("name") <= 120);
alter table "better_supabase"."subject_collections" add column if not exists "description" text constraint bsb_subject_collections_description_check check (length("description") <= 2000);
alter table "better_supabase"."subject_collections" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."subject_collections" add column if not exists "created_by" uuid;
alter table "better_supabase"."subject_collections" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."subject_collections" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "subject_collections_id_idx" on "better_supabase"."subject_collections" ("id");
create index if not exists subject_collections_tenant_type_idx on "better_supabase"."subject_collections" ("tenant_id", "subject_type", lower("name"));
create index if not exists subject_collections_owner_idx on "better_supabase"."subject_collections" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."subject_collections" enable row level security;
grant select on "better_supabase"."subject_collections" to authenticated;
grant all on "better_supabase"."subject_collections" to service_role;

-- better_supabase.subject_collection_entries is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."subject_collection_entries" add column if not exists "collection_id" uuid references "better_supabase"."subject_collections" ("id") on delete cascade;
alter table "better_supabase"."subject_collection_entries" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."subject_collection_entries" add column if not exists "subject_type" text;
alter table "better_supabase"."subject_collection_entries" add column if not exists "subject_id" text;
alter table "better_supabase"."subject_collection_entries" add column if not exists "rank" text collate "C";
alter table "better_supabase"."subject_collection_entries" add column if not exists "added_by" uuid;
alter table "better_supabase"."subject_collection_entries" add column if not exists "added_at" timestamptz not null default now();
create unique index if not exists "bsb_subject_collection_entries_subject_key" on "better_supabase"."subject_collection_entries" ("collection_id", "subject_id");
create index if not exists subject_collection_entries_rank_idx on "better_supabase"."subject_collection_entries" ("collection_id", "rank", "subject_id");
create index if not exists subject_collection_entries_subject_idx on "better_supabase"."subject_collection_entries" ("subject_type", "subject_id");
alter table "better_supabase"."subject_collection_entries" enable row level security;
grant select on "better_supabase"."subject_collection_entries" to authenticated;
grant all on "better_supabase"."subject_collection_entries" to service_role;

-- better_supabase.collection_favorites is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."collection_favorites" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."collection_favorites" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."collection_favorites" add column if not exists "subject_type" text;
alter table "better_supabase"."collection_favorites" add column if not exists "subject_id" text;
alter table "better_supabase"."collection_favorites" add column if not exists "rank" text collate "C";
alter table "better_supabase"."collection_favorites" add column if not exists "created_at" timestamptz not null default now();
create unique index if not exists "bsb_collection_favorites_subject_key" on "better_supabase"."collection_favorites" ("user_id", "subject_type", "subject_id");
create index if not exists "collection_favorites_user_rank_idx" on "better_supabase"."collection_favorites" ("user_id", "tenant_id", "rank");
create index if not exists "collection_favorites_subject_idx" on "better_supabase"."collection_favorites" ("subject_type", "subject_id");
alter table "better_supabase"."collection_favorites" enable row level security;
grant select on "better_supabase"."collection_favorites" to authenticated;
grant all on "better_supabase"."collection_favorites" to service_role;

-- better_supabase.collection_star_folders is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."collection_star_folders" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."collection_star_folders" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."collection_star_folders" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."collection_star_folders" add column if not exists "name" text constraint bsb_collection_star_folders_name_check check (length("name") >= 1 and length("name") <= 120);
alter table "better_supabase"."collection_star_folders" add column if not exists "rank" text collate "C" not null default 'V';
create index if not exists "collection_star_folders_id_idx" on "better_supabase"."collection_star_folders" ("id");
alter table "better_supabase"."collection_star_folders" enable row level security;
alter table "better_supabase"."collection_favorites" add column if not exists "folder_id" uuid references "better_supabase"."collection_star_folders" ("id") on delete set null;
create index if not exists "collection_star_folders_user_idx" on "better_supabase"."collection_star_folders" ("user_id");
create index if not exists "collection_favorites_folder_idx" on "better_supabase"."collection_favorites" ("folder_id") where "folder_id" is not null;

create or replace function "better_supabase"."save_star_folder"(tenant uuid, id uuid, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."collection_star_folders";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if save_star_folder.id is null then
    insert into "better_supabase"."collection_star_folders" ("user_id", "tenant_id", "name")
    values (auth.uid(), save_star_folder.tenant, save_star_folder.name)
    returning * into v_row;
  else
    update "better_supabase"."collection_star_folders" x
    set "name" = save_star_folder.name
    where x."id" = save_star_folder.id and x."user_id" = auth.uid()
    returning * into v_row;
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_star_folder"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_star_folders" x
  where x."id" = remove_star_folder.id and x."user_id" = auth.uid();
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."remove_star_folder"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_star_folder"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."move_star"(subject_type text, subject_id text, folder uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."collection_favorites" x
  set "folder_id" = move_star.folder
  where x."user_id" = auth.uid()
    and x."subject_type" = move_star.subject_type
    and x."subject_id" = move_star.subject_id;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."move_star"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."move_star"(text, text, uuid) to authenticated, service_role;


-- better_supabase.saved_items is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."saved_items" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."saved_items" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."saved_items" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."saved_items" add column if not exists "subject_type" text;
alter table "better_supabase"."saved_items" add column if not exists "subject_id" text;
alter table "better_supabase"."saved_items" add column if not exists "note" text constraint bsb_saved_items_note_check check (length("note") <= 1000);
alter table "better_supabase"."saved_items" add column if not exists "remind_at" timestamptz;
alter table "better_supabase"."saved_items" add column if not exists "reminded_at" timestamptz;
alter table "better_supabase"."saved_items" add column if not exists "completed_at" timestamptz;
alter table "better_supabase"."saved_items" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "saved_items_id_idx" on "better_supabase"."saved_items" ("id");
create unique index if not exists "bsb_saved_items_subject_key" on "better_supabase"."saved_items" ("user_id", "subject_type", "subject_id");
create index if not exists saved_items_user_idx on "better_supabase"."saved_items" ("user_id", "tenant_id", "created_at" desc, "id" desc);
create index if not exists saved_items_subject_idx on "better_supabase"."saved_items" ("subject_type", "subject_id");
create index if not exists saved_items_due_idx on "better_supabase"."saved_items" ("remind_at") where "reminded_at" is null and "completed_at" is null;
alter table "better_supabase"."saved_items" enable row level security;
grant select on "better_supabase"."saved_items" to authenticated;
grant all on "better_supabase"."saved_items" to service_role;

-- A collection is visible to its owner, its team's members or the whole
-- tenant. An entry is visible when its collection is and the caller can
-- read its record, so a shared list never shows a record to someone who
-- can't open it. Stars and saved items are the caller's own.
create policy bsb_subject_collections_select on "better_supabase"."subject_collections"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))) and (
  ("scope" = 'user' and "owner_id" = (select auth.uid()))
  or ("scope" = 'team' and false)
  or "scope" = 'tenant'
));
create policy bsb_subject_collection_entries_select on "better_supabase"."subject_collection_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and exists (select 1 from "better_supabase"."subject_collections" c where c."id" = "collection_id")
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_collection_favorites_select on "better_supabase"."collection_favorites"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_saved_items_select on "better_supabase"."saved_items"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- A list of one subject type, owned by the caller (scope user), a team
-- they belong to, or the whole tenant. Shared scopes need collections.share.

create or replace function "better_supabase"."create_collection"(tenant uuid, subject_type text, name text, scope text, team text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_scope text := coalesce(create_collection.scope, 'user');
  v_name text := nullif(trim(create_collection.name), '');
  v_service boolean := auth.role() = 'service_role';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_scope not in ('user', 'team', 'tenant') then
    raise exception 'scope must be user, team or tenant' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if create_collection.subject_type is null or not (create_collection.subject_type = any ('{}'::text[])) then
    raise exception 'not a subject type in config.recordTypes' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_UNKNOWN';
  end if;
  if v_name is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  if not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.write'), false)) then
    raise exception 'not allowed to create collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'user' and auth.uid() is null then
    raise exception 'a personal collection needs a signed-in user' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_scope <> 'user' and not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.share'), false)) then
    raise exception 'not allowed to share collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'team' then
    if create_collection.team is null then
      raise exception 'a team collection needs a team' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    if not (v_service or false) then
      raise exception 'not a member of this team' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_create"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using create_collection.tenant, create_collection.subject_type, v_scope;
    end if;
  end;
  insert into "better_supabase"."subject_collections" ("tenant_id", "subject_type", "scope", "owner_id", "team_id", "name", "description", "created_by")
  values (create_collection.tenant, create_collection.subject_type, better_supabase.as_column_type(v_scope, (null::"better_supabase"."subject_collections")."scope"),
    case when v_scope = 'user' then auth.uid() end,
    case when v_scope = 'team' then create_collection.team end,
    v_name, nullif(trim(create_collection.description), ''), auth.uid())
  returning "id" into v_id;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_id);
end;
$$;
revoke execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) to authenticated, service_role;

-- A null name keeps it; an empty description clears it, a null one keeps it.

create or replace function "better_supabase"."rename_collection"(collection uuid, name text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rename_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if rename_collection.name is not null and nullif(trim(rename_collection.name), '') is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  update "better_supabase"."subject_collections" x set
    "name" = coalesce(trim(rename_collection.name), x."name"),
    "description" = case when rename_collection.description is null then x."description"
      else nullif(trim(rename_collection.description), '') end,
    "updated_at" = now()
  where x."id" = v_row."id";
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_row."id");
end;
$$;
revoke execute on function "better_supabase"."rename_collection"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rename_collection"(uuid, text, text) to authenticated, service_role;

-- Archives a collection (archived true) or restores it. An archived
-- collection keeps its entries but takes no changes to them.
create or replace function "better_supabase"."archive_collection"(collection uuid, archived boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = archive_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  update "better_supabase"."subject_collections" x set
    "archived_at" = case when coalesce(archive_collection.archived, true) then coalesce(x."archived_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id";
  if coalesce(archive_collection.archived, true) and v_row."archived_at" is null then
    null;
  elsif not coalesce(archive_collection.archived, true) and v_row."archived_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."archive_collection"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_collection"(uuid, boolean) to authenticated, service_role;

-- The collections the caller sees in a tenant, by name: every subject type
-- when subject_type is null, archived ones only with include_archived.
create or replace function "better_supabase"."list_collections"(tenant uuid, subject_type text, include_archived boolean)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  where x."tenant_id" = list_collections.tenant
    and (list_collections.subject_type is null or x."subject_type" = list_collections.subject_type)
    and (coalesce(list_collections.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_collections"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_collections"(uuid, text, boolean) to authenticated, service_role;

-- The collections the caller sees as a keyset page, by name (ADR 1077). filters
-- is { subjectType, scope (each a value or a list), includeArchived (true),
-- search, sort (name, createdAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. Row security decides what is visible.
create or replace function "better_supabase"."page_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_collections.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('subjectType', 'scope') then
      raise exception 'facet is one of subjectType, scope' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'subjectType' then (x."subject_type")::text when 'scope' then (x."scope"::text)::text end) as v
      from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt') then
    raise exception 'sort is one of name, createdAt' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."tenant_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller sees (row security decides), or null.
create or replace function "better_supabase"."get_collection"(collection uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at")
  from "better_supabase"."subject_collections" x
  where x."id" = get_collection.collection
$$;
revoke execute on function "better_supabase"."get_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_collection"(uuid) to authenticated, service_role;

-- Adds records to the end of a collection, in the order given. Ids already
-- in it are skipped; one the caller can't read fails the whole call.
-- subject_type, when given, must be the collection's.
create or replace function "better_supabase"."create_collection_entries"(collection uuid, subject_ids text[], subject_type text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_last text;
  v_rank text;
  v_added text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(create_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = create_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  if create_collection_entries.subject_type is not null and create_collection_entries.subject_type <> v_row."subject_type" then
    raise exception 'the collection holds another subject type' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_MISMATCH';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", create_collection_entries.subject_ids;
    end if;
  end;
  select max(e."rank") into v_last from "better_supabase"."subject_collection_entries" e where e."collection_id" = v_row."id";
  for v_id in
    select u.id from unnest(coalesce(create_collection_entries.subject_ids, '{}')) with ordinality u (id, n)
    where u.id is not null
    group by u.id order by min(u.n)
  loop
    if not false then
      raise exception 'a record is unknown or not readable in this organization' using errcode = '42501', hint = 'COLLECTION_SUBJECT_FORBIDDEN';
    end if;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."subject_collection_entries" ("collection_id", "tenant_id", "subject_type", "subject_id", "rank", "added_by")
    values (v_row."id", v_row."tenant_id", v_row."subject_type", v_id, v_rank, auth.uid())
    on conflict ("collection_id", "subject_id") do nothing;
    if found then
      v_last := v_rank;
      v_added := v_added || v_id;
      null;
    end if;
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", v_added;
    end if;
  end;
  return jsonb_build_object('added', to_jsonb(v_added));
end;
$$;
revoke execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) from public, anon;
grant execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) to authenticated, service_role;

-- Removes the records the caller can read from a collection; returns how many.
create or replace function "better_supabase"."delete_collection_entries"(collection uuid, subject_ids text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(delete_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = delete_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  for v_id in
    delete from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = v_row."id"
      and e."subject_id" = any (coalesce(delete_collection_entries.subject_ids, '{}'))
      and (auth.role() = 'service_role' or "better_supabase"."can_subject"(e."subject_type", e."subject_id", 'read'))
    returning e."subject_id"
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) to authenticated, service_role;

create or replace function "better_supabase"."rank_collection_entry"(collection uuid, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_collection_entry.rank is null or rank_collection_entry.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'COLLECTION_RANK_INVALID';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rank_collection_entry.collection;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  update "better_supabase"."subject_collection_entries" e set "rank" = rank_collection_entry.rank
  where e."collection_id" = v_row."id" and e."subject_id" = rank_collection_entry.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) to authenticated, service_role;

-- A page of a collection's entries in rank order, with each record's title
-- and URL. after_rank and after_id continue after the previous page's last
-- entry. Entries whose record the caller can't read are left out.
create or replace function "better_supabase"."collection_entries"(collection uuid, after_rank text, after_id text, page_size integer)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.rank, p.id), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'collectionId', e."collection_id",
      'subjectType', e."subject_type",
      'subjectId', e."subject_id",
      'rank', e."rank",
      'addedBy', e."added_by",
      'addedAt', e."added_at",
      'title', "better_supabase"."subject_title"(e."subject_type", e."subject_id"),
      'url', "better_supabase"."subject_url"(e."subject_type", e."subject_id")
    ) as value, e."rank" as rank, e."subject_id" collate "C" as id
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_entries.collection
      and (collection_entries.after_rank is null
        or (e."rank", e."subject_id" collate "C") > (collection_entries.after_rank collate "C", coalesce(collection_entries.after_id, '') collate "C"))
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_entries.page_size, 50), 1), 200)
  ) p
$$;
revoke execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) to authenticated, service_role;

-- The ids of a collection's records the caller can read, in rank order, at
-- most max_ids (default 500, up to 1000): a saved view's "in list" filter.
create or replace function "better_supabase"."collection_subject_ids"(collection uuid, max_ids integer)
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(array_agg(p.id order by p.rank, p.id), '{}')
  from (
    select e."subject_id" collate "C" as id, e."rank" as rank
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_subject_ids.collection
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_subject_ids.max_ids, 500), 1), 1000)
  ) p
$$;
revoke execute on function "better_supabase"."collection_subject_ids"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."collection_subject_ids"(uuid, integer) to authenticated, service_role;

-- The active collections the caller sees that hold a record, by name.
create or replace function "better_supabase"."collections_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."tenant_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  join "better_supabase"."subject_collection_entries" e on e."collection_id" = x."id"
  where e."subject_type" = collections_of.subject_type
    and e."subject_id" = collections_of.subject_id
    and x."archived_at" is null
$$;
revoke execute on function "better_supabase"."collections_of"(text, text) from public, anon;
grant execute on function "better_supabase"."collections_of"(text, text) to authenticated, service_role;

-- Stars a record the caller can read, at the end of their favorites. A
-- record already starred keeps its place.
create or replace function "better_supabase"."star_subject"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'a star needs a signed-in user' using errcode = '22023', hint = 'FAVORITE_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', star_subject.tenant, 'collections.read'), false) then
    raise exception 'not allowed to star records' using errcode = '42501', hint = 'FAVORITE_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'FAVORITE_SUBJECT_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id
  ) then
    select max(f."rank") into v_last from "better_supabase"."collection_favorites" f
      where f."user_id" = v_user and f."tenant_id" = star_subject.tenant;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."collection_favorites" ("user_id", "tenant_id", "subject_type", "subject_id", "rank")
    values (v_user, star_subject.tenant, star_subject.subject_type, star_subject.subject_id, v_rank)
    on conflict ("user_id", "subject_type", "subject_id") do nothing;
  end if;
  return (select jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id);
end;
$$;
revoke execute on function "better_supabase"."star_subject"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."star_subject"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."unstar_subject"(subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_favorites" f
  where f."user_id" = auth.uid() and f."subject_type" = unstar_subject.subject_type and f."subject_id" = unstar_subject.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."unstar_subject"(text, text) from public, anon;
grant execute on function "better_supabase"."unstar_subject"(text, text) to authenticated, service_role;

create or replace function "better_supabase"."rank_star"(subject_type text, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_star.rank is null or rank_star.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'FAVORITE_RANK_INVALID';
  end if;
  update "better_supabase"."collection_favorites" f set "rank" = rank_star.rank
  where f."user_id" = auth.uid() and f."subject_type" = rank_star.subject_type and f."subject_id" = rank_star.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_star"(text, text, text) from public, anon;
grant execute on function "better_supabase"."rank_star"(text, text, text) to authenticated, service_role;

-- The caller's stars in a tenant in sidebar order, with each record's title
-- and URL: every subject type when subject_type is null.
create or replace function "better_supabase"."starred_subjects"(tenant uuid, subject_type text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."tenant_id",
      'rank', f."rank",
      'starredAt', f."created_at") || jsonb_build_object(
      'title', "better_supabase"."subject_title"(f."subject_type", f."subject_id"),
      'url', "better_supabase"."subject_url"(f."subject_type", f."subject_id"))
    order by f."rank", f."subject_type", f."subject_id" collate "C"), '[]'::jsonb)
  from "better_supabase"."collection_favorites" f
  where f."user_id" = (select auth.uid())
    and f."tenant_id" = starred_subjects.tenant
    and (starred_subjects.subject_type is null or f."subject_type" = starred_subjects.subject_type)
$$;
revoke execute on function "better_supabase"."starred_subjects"(uuid, text) from public, anon;
grant execute on function "better_supabase"."starred_subjects"(uuid, text) to authenticated, service_role;

-- Saves a record the caller can read for later. Saving it again replaces the
-- note and reminder and reopens a completed item.
create or replace function "better_supabase"."upsert_for_later"(tenant uuid, subject_type text, subject_id text, note text default null, remind_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_note text := nullif(btrim(upsert_for_later.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'saving for later needs a signed-in user' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_for_later.tenant, 'collections.read'), false) then
    raise exception 'not allowed to save records' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'SAVED_ITEM_SUBJECT_FORBIDDEN';
  end if;
  if length(v_note) > 1000 then
    raise exception 'a note holds at most 1000 characters' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if upsert_for_later.remind_at is not null and upsert_for_later.remind_at <= now() then
    raise exception 'the reminder time must be in the future' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  insert into "better_supabase"."saved_items" ("user_id", "tenant_id", "subject_type", "subject_id", "note", "remind_at")
  values (v_user, upsert_for_later.tenant, upsert_for_later.subject_type, upsert_for_later.subject_id, v_note, upsert_for_later.remind_at)
  on conflict ("user_id", "subject_type", "subject_id") do update
    set "note" = excluded."note",
      "remind_at" = excluded."remind_at",
      "reminded_at" = null,
      "completed_at" = null;
  return (select jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") from "better_supabase"."saved_items" s
    where s."user_id" = v_user and s."subject_type" = upsert_for_later.subject_type and s."subject_id" = upsert_for_later.subject_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) to authenticated, service_role;

-- Marks one of the caller's saved items completed, or open again with
-- completed false.
create or replace function "better_supabase"."complete_saved_item"(item uuid, completed boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."saved_items" s
    set "completed_at" = case when complete_saved_item.completed then coalesce(s."completed_at", now()) end
    where s."id" = complete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_saved_item"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."complete_saved_item"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."delete_saved_item"(item uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."saved_items" s
    where s."id" = delete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."delete_saved_item"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_saved_item"(uuid) to authenticated, service_role;

-- The caller's saved items in a tenant, the newest first, with each record's
-- title and URL: the open ones, or the completed ones with completed true.
create or replace function "better_supabase"."list_saved_items"(tenant uuid, completed boolean default false, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(item order by created_at desc, id desc), '[]'::jsonb)
  from (
    select s."created_at" as created_at, s."id" as id, jsonb_build_object(
      'id', s."id",
      'organizationId', s."tenant_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") || jsonb_build_object(
        'title', "better_supabase"."subject_title"(s."subject_type", s."subject_id"),
        'url', "better_supabase"."subject_url"(s."subject_type", s."subject_id")) as item
    from "better_supabase"."saved_items" s
    where s."user_id" = (select auth.uid())
      and s."tenant_id" = list_saved_items.tenant
      and (s."completed_at" is not null) = coalesce(list_saved_items.completed, false)
      and (list_saved_items.before is null
        or (s."created_at", s."id") < (list_saved_items.before, coalesce(list_saved_items.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
    order by s."created_at" desc, s."id" desc
    limit least(greatest(coalesce(list_saved_items.max_rows, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) to authenticated, service_role;

-- Service role. Claims the open saved items whose reminder time has passed,
-- records saved_item.reminded for each and returns them. A claimed item is not
-- returned again until it is saved with a new reminder.
create or replace function "better_supabase"."remind_due_saved_items"(max_rows integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."saved_items"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not auth.role() = 'service_role' then
    raise exception 'only the service role sends saved item reminders' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."saved_items" s set "reminded_at" = now()
    where s."id" in (
      select d."id" from "better_supabase"."saved_items" d
      where d."remind_at" <= now() and d."reminded_at" is null and d."completed_at" is null
      order by d."remind_at", d."id"
      limit least(greatest(coalesce(remind_due_saved_items.max_rows, 100), 1), 500)
      for update skip locked
    )
    returning s.*
  loop
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', v_row."id",
      'organizationId', v_row."tenant_id",
      'userId', v_row."user_id",
      'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id",
      'note', v_row."note",
      'remindAt', v_row."remind_at",
      'remindedAt', v_row."reminded_at",
      'completedAt', v_row."completed_at",
      'createdAt', v_row."created_at"));
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."remind_due_saved_items"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."remind_due_saved_items"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."subject_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."subject_collection_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collection_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collection_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collection_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."collection_favorites" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."collection_favorites" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."collection_favorites" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."collection_favorites" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."saved_items" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."saved_items" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."saved_items" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."saved_items" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "subject_collection_entries_tenant_idx" on "better_supabase"."subject_collection_entries" ("tenant_id");
create index if not exists "collection_favorites_tenant_idx" on "better_supabase"."collection_favorites" ("tenant_id");
create index if not exists "saved_items_tenant_idx" on "better_supabase"."saved_items" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."subject_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block-data collections
-- @bsb-hash sha256:5cfc756ef45516c641430f0bc9a3e1bbf70862c367e4ff02a7bddb4e6079f24f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('collections', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block collections@3 managed
-- @bsb-hash sha256:25edd817588787145bc57cc8f3d262b5b7acd329cd7a182dc9150af037ffa8cb
-- Favorites (a member's ranked stars on any registered record), lists (named, static collections of one subject type owned by a user, a team or the organization) and saved items (a member's records to come back to, with a note and a reminder), with entries hidden unless the caller can read their record.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Favorites (a member's starred records, ranked for a sidebar), lists (named,
-- static collections of one subject type) and saved items (a member's records
-- to come back to, with a reminder) on config.recordTypes records.

create table "better_supabase"."subject_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "subject_type" text not null,
  "scope" text not null default 'user' constraint bsb_subject_collections_scope_check check ("scope" in ('user', 'team', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "name" text not null constraint bsb_subject_collections_name_check check (length("name") >= 1 and length("name") <= 120),
  "description" text constraint bsb_subject_collections_description_check check (length("description") <= 2000),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_subject_collections_check check ("scope" <> 'user' or "owner_id" is not null),
  constraint bsb_subject_collections_check1 check ("scope" <> 'team' or "team_id" is not null)
);
create index subject_collections_tenant_type_idx on "better_supabase"."subject_collections" ("org_id", "subject_type", lower("name"));
create index subject_collections_owner_idx on "better_supabase"."subject_collections" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."subject_collections" enable row level security;
revoke all on "better_supabase"."subject_collections" from public, anon, authenticated;
grant select on "better_supabase"."subject_collections" to authenticated;
grant all on "better_supabase"."subject_collections" to service_role;

create table "better_supabase"."subject_collection_entries" (
  "collection_id" uuid not null references "better_supabase"."subject_collections" ("id") on delete cascade,
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "added_by" uuid,
  "added_at" timestamptz not null default now(),
  primary key ("collection_id", "subject_id")
);
create index subject_collection_entries_rank_idx on "better_supabase"."subject_collection_entries" ("collection_id", "rank", "subject_id");
create index subject_collection_entries_subject_idx on "better_supabase"."subject_collection_entries" ("subject_type", "subject_id");
alter table "better_supabase"."subject_collection_entries" enable row level security;
revoke all on "better_supabase"."subject_collection_entries" from public, anon, authenticated;
grant select on "better_supabase"."subject_collection_entries" to authenticated;
grant all on "better_supabase"."subject_collection_entries" to service_role;

create table "better_supabase"."collection_favorites" (
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "rank" text collate "C" not null,
  "created_at" timestamptz not null default now(),
  primary key ("user_id", "subject_type", "subject_id")
);
create index "collection_favorites_user_rank_idx" on "better_supabase"."collection_favorites" ("user_id", "org_id", "rank");
create index "collection_favorites_subject_idx" on "better_supabase"."collection_favorites" ("subject_type", "subject_id");
alter table "better_supabase"."collection_favorites" enable row level security;
revoke all on "better_supabase"."collection_favorites" from public, anon, authenticated;
grant select on "better_supabase"."collection_favorites" to authenticated;
grant all on "better_supabase"."collection_favorites" to service_role;

create table "better_supabase"."collection_star_folders" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "org_id" uuid not null,
  "name" text not null constraint bsb_collection_star_folders_name_check check (length("name") >= 1 and length("name") <= 120),
  "rank" text collate "C" not null default 'V'
);
alter table "better_supabase"."collection_star_folders" enable row level security;
alter table "better_supabase"."collection_favorites" add column "folder_id" uuid references "better_supabase"."collection_star_folders" ("id") on delete set null;
create index "collection_star_folders_user_idx" on "better_supabase"."collection_star_folders" ("user_id");
create index "collection_favorites_folder_idx" on "better_supabase"."collection_favorites" ("folder_id") where "folder_id" is not null;

create or replace function "better_supabase"."save_star_folder"(tenant uuid, id uuid, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."collection_star_folders";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if save_star_folder.id is null then
    insert into "better_supabase"."collection_star_folders" ("user_id", "org_id", "name")
    values (auth.uid(), save_star_folder.tenant, save_star_folder.name)
    returning * into v_row;
  else
    update "better_supabase"."collection_star_folders" x
    set "name" = save_star_folder.name
    where x."id" = save_star_folder.id and x."user_id" = auth.uid()
    returning * into v_row;
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."save_star_folder"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_star_folder"(id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_star_folders" x
  where x."id" = remove_star_folder.id and x."user_id" = auth.uid();
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."remove_star_folder"(uuid) from public, anon;
grant execute on function "better_supabase"."remove_star_folder"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."move_star"(subject_type text, subject_id text, folder uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."collection_favorites" x
  set "folder_id" = move_star.folder
  where x."user_id" = auth.uid()
    and x."subject_type" = move_star.subject_type
    and x."subject_id" = move_star.subject_id;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."move_star"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."move_star"(text, text, uuid) to authenticated, service_role;


create table "better_supabase"."saved_items" (
  "id" uuid primary key default gen_random_uuid(),
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "note" text constraint bsb_saved_items_note_check check (length("note") <= 1000),
  "remind_at" timestamptz,
  "reminded_at" timestamptz,
  "completed_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("user_id", "subject_type", "subject_id")
);
create index saved_items_user_idx on "better_supabase"."saved_items" ("user_id", "org_id", "created_at" desc, "id" desc);
create index saved_items_subject_idx on "better_supabase"."saved_items" ("subject_type", "subject_id");
create index saved_items_due_idx on "better_supabase"."saved_items" ("remind_at") where "reminded_at" is null and "completed_at" is null;
alter table "better_supabase"."saved_items" enable row level security;
revoke all on "better_supabase"."saved_items" from public, anon, authenticated;
grant select on "better_supabase"."saved_items" to authenticated;
grant all on "better_supabase"."saved_items" to service_role;

-- A collection is visible to its owner, its team's members or the whole
-- tenant. An entry is visible when its collection is and the caller can
-- read its record, so a shared list never shows a record to someone who
-- can't open it. Stars and saved items are the caller's own.
create policy bsb_subject_collections_read on "better_supabase"."subject_collections"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))) and (
  ("scope" = 'user' and "owner_id" = (select auth.uid()))
  or ("scope" = 'team' and false)
  or "scope" = 'tenant'
));
create policy bsb_subject_collection_entries_read on "better_supabase"."subject_collection_entries"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and exists (select 1 from "better_supabase"."subject_collections" c where c."id" = "collection_id")
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_collection_favorites_read on "better_supabase"."collection_favorites"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "org_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));
create policy bsb_saved_items_read on "better_supabase"."saved_items"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  and "org_id" = any(array(select better_supabase.tenant_ids_with('collections.read')))
  and "better_supabase"."can_subject"("subject_type", "subject_id", 'read'));

-- A list of one subject type, owned by the caller (scope user), a team
-- they belong to, or the whole tenant. Shared scopes need collections.share.

create or replace function "better_supabase"."create_collection"(tenant uuid, subject_type text, name text, scope text, team text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_scope text := coalesce(create_collection.scope, 'user');
  v_name text := nullif(trim(create_collection.name), '');
  v_service boolean := auth.role() = 'service_role';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_scope not in ('user', 'team', 'tenant') then
    raise exception 'scope must be user, team or tenant' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if create_collection.subject_type is null or not (create_collection.subject_type = any ('{}'::text[])) then
    raise exception 'not a subject type in config.recordTypes' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_UNKNOWN';
  end if;
  if v_name is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  if not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.write'), false)) then
    raise exception 'not allowed to create collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'user' and auth.uid() is null then
    raise exception 'a personal collection needs a signed-in user' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_scope <> 'user' and not (v_service or coalesce(better_supabase.can('tenant', create_collection.tenant, 'collections.share'), false)) then
    raise exception 'not allowed to share collections' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_scope = 'team' then
    if create_collection.team is null then
      raise exception 'a team collection needs a team' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    if not (v_service or false) then
      raise exception 'not a member of this team' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_create"(uuid, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text)', v_hook::oid::regproc)
        using create_collection.tenant, create_collection.subject_type, v_scope;
    end if;
  end;
  insert into "better_supabase"."subject_collections" ("org_id", "subject_type", "scope", "owner_id", "team_id", "name", "description", "created_by")
  values (create_collection.tenant, create_collection.subject_type, v_scope,
    case when v_scope = 'user' then auth.uid() end,
    case when v_scope = 'team' then create_collection.team end,
    v_name, nullif(trim(create_collection.description), ''), auth.uid())
  returning "id" into v_id;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_id);
end;
$$;
revoke execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_collection"(uuid, text, text, text, text, text) to authenticated, service_role;

-- A null name keeps it; an empty description clears it, a null one keeps it.

create or replace function "better_supabase"."rename_collection"(collection uuid, name text, description text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rename_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if rename_collection.name is not null and nullif(trim(rename_collection.name), '') is null then
    raise exception 'a name is required' using errcode = '23502', hint = 'COLLECTION_NAME_REQUIRED';
  end if;
  update "better_supabase"."subject_collections" x set
    "name" = coalesce(trim(rename_collection.name), x."name"),
    "description" = case when rename_collection.description is null then x."description"
      else nullif(trim(rename_collection.description), '') end,
    "updated_at" = now()
  where x."id" = v_row."id";
  return (select jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") from "better_supabase"."subject_collections" x where x."id" = v_row."id");
end;
$$;
revoke execute on function "better_supabase"."rename_collection"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rename_collection"(uuid, text, text) to authenticated, service_role;

-- Archives a collection (archived true) or restores it. An archived
-- collection keeps its entries but takes no changes to them.
create or replace function "better_supabase"."archive_collection"(collection uuid, archived boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = archive_collection.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role'
    or (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.write'), false))
    or (v_row."scope" <> 'user' and coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.share'), false))) then
    raise exception 'not allowed to change this collection' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  update "better_supabase"."subject_collections" x set
    "archived_at" = case when coalesce(archive_collection.archived, true) then coalesce(x."archived_at", now()) end,
    "updated_at" = now()
  where x."id" = v_row."id";
  if coalesce(archive_collection.archived, true) and v_row."archived_at" is null then
    null;
  elsif not coalesce(archive_collection.archived, true) and v_row."archived_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."archive_collection"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_collection"(uuid, boolean) to authenticated, service_role;

-- The collections the caller sees in a tenant, by name: every subject type
-- when subject_type is null, archived ones only with include_archived.
create or replace function "better_supabase"."list_collections"(tenant uuid, subject_type text, include_archived boolean)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  where x."org_id" = list_collections.tenant
    and (list_collections.subject_type is null or x."subject_type" = list_collections.subject_type)
    and (coalesce(list_collections.include_archived, false) or x."archived_at" is null)
$$;
revoke execute on function "better_supabase"."list_collections"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."list_collections"(uuid, text, boolean) to authenticated, service_role;

-- The collections the caller sees as a keyset page, by name (ADR 1077). filters
-- is { subjectType, scope (each a value or a list), includeArchived (true),
-- search, sort (name, createdAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. Row security decides what is visible.
create or replace function "better_supabase"."page_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_collections.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('subjectType', 'scope') then
      raise exception 'facet is one of subjectType, scope' using errcode = '22023', hint = 'COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'subjectType' then (x."subject_type")::text when 'scope' then (x."scope"::text)::text end) as v
      from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt') then
    raise exception 'sort is one of name, createdAt' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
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
      select 1 from "better_supabase"."subject_collections" x
      where x."org_id" = page_collections.tenant
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'scope' is not null
        and jsonb_typeof(v_filters -> 'scope') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'scope') = 'array'
          and jsonb_array_length(v_filters -> 'scope') = 0
        )
      )
      or x."scope"::text = any((case
        when jsonb_typeof(v_filters -> 'scope') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'scope'))
        else array[v_filters ->> 'scope']
      end)::text[])
    )
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."name" ilike v_search or coalesce(x."description", '') ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller sees (row security decides), or null.
create or replace function "better_supabase"."get_collection"(collection uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at")
  from "better_supabase"."subject_collections" x
  where x."id" = get_collection.collection
$$;
revoke execute on function "better_supabase"."get_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_collection"(uuid) to authenticated, service_role;

-- Adds records to the end of a collection, in the order given. Ids already
-- in it are skipped; one the caller can't read fails the whole call.
-- subject_type, when given, must be the collection's.
create or replace function "better_supabase"."create_collection_entries"(collection uuid, subject_ids text[], subject_type text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_last text;
  v_rank text;
  v_added text[] := '{}';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(create_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = create_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  if create_collection_entries.subject_type is not null and create_collection_entries.subject_type <> v_row."subject_type" then
    raise exception 'the collection holds another subject type' using errcode = '22023', hint = 'COLLECTION_SUBJECT_TYPE_MISMATCH';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", create_collection_entries.subject_ids;
    end if;
  end;
  select max(e."rank") into v_last from "better_supabase"."subject_collection_entries" e where e."collection_id" = v_row."id";
  for v_id in
    select u.id from unnest(coalesce(create_collection_entries.subject_ids, '{}')) with ordinality u (id, n)
    where u.id is not null
    group by u.id order by min(u.n)
  loop
    if not false then
      raise exception 'a record is unknown or not readable in this organization' using errcode = '42501', hint = 'COLLECTION_SUBJECT_FORBIDDEN';
    end if;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."subject_collection_entries" ("collection_id", "org_id", "subject_type", "subject_id", "rank", "added_by")
    values (v_row."id", v_row."org_id", v_row."subject_type", v_id, v_rank, auth.uid())
    on conflict ("collection_id", "subject_id") do nothing;
    if found then
      v_last := v_rank;
      v_added := v_added || v_id;
      null;
    end if;
  end loop;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_collection_add"(uuid, text[])');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text[])', v_hook::oid::regproc)
        using v_row."id", v_added;
    end if;
  end;
  return jsonb_build_object('added', to_jsonb(v_added));
end;
$$;
revoke execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) from public, anon;
grant execute on function "better_supabase"."create_collection_entries"(uuid, text[], text) to authenticated, service_role;

-- Removes the records the caller can read from a collection; returns how many.
create or replace function "better_supabase"."delete_collection_entries"(collection uuid, subject_ids text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
  v_id text;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  
  if cardinality(delete_collection_entries.subject_ids) > 1000 then
    raise exception 'at most 1000 ids per call' using errcode = '22023', hint = 'COLLECTION_TOO_MANY';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = delete_collection_entries.collection for update;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  for v_id in
    delete from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = v_row."id"
      and e."subject_id" = any (coalesce(delete_collection_entries.subject_ids, '{}'))
      and (auth.role() = 'service_role' or "better_supabase"."can_subject"(e."subject_type", e."subject_id", 'read'))
    returning e."subject_id"
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) from public, anon;
grant execute on function "better_supabase"."delete_collection_entries"(uuid, text[]) to authenticated, service_role;

create or replace function "better_supabase"."rank_collection_entry"(collection uuid, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."subject_collections";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_collection_entry.rank is null or rank_collection_entry.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'COLLECTION_RANK_INVALID';
  end if;
  
  select * into v_row from "better_supabase"."subject_collections" where "id" = rank_collection_entry.collection;
  if not found or not (auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) then
    raise exception 'collection not found' using errcode = 'P0002', hint = 'COLLECTION_NOT_FOUND';
  end if;
  
  if not (auth.role() = 'service_role' or ((auth.role() = 'service_role' or (coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and false)
      or v_row."scope" = 'tenant'))) and coalesce(better_supabase.can('tenant', v_row."org_id", 'collections.write'), false))) then
    raise exception 'not allowed to change this collection''s entries' using errcode = '42501', hint = 'COLLECTION_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the collection is archived' using errcode = '55000', hint = 'COLLECTION_ARCHIVED';
  end if;
  update "better_supabase"."subject_collection_entries" e set "rank" = rank_collection_entry.rank
  where e."collection_id" = v_row."id" and e."subject_id" = rank_collection_entry.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."rank_collection_entry"(uuid, text, text) to authenticated, service_role;

-- A page of a collection's entries in rank order, with each record's title
-- and URL. after_rank and after_id continue after the previous page's last
-- entry. Entries whose record the caller can't read are left out.
create or replace function "better_supabase"."collection_entries"(collection uuid, after_rank text, after_id text, page_size integer)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.rank, p.id), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'collectionId', e."collection_id",
      'subjectType', e."subject_type",
      'subjectId', e."subject_id",
      'rank', e."rank",
      'addedBy', e."added_by",
      'addedAt', e."added_at",
      'title', "better_supabase"."subject_title"(e."subject_type", e."subject_id"),
      'url', "better_supabase"."subject_url"(e."subject_type", e."subject_id")
    ) as value, e."rank" as rank, e."subject_id" collate "C" as id
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_entries.collection
      and (collection_entries.after_rank is null
        or (e."rank", e."subject_id" collate "C") > (collection_entries.after_rank collate "C", coalesce(collection_entries.after_id, '') collate "C"))
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_entries.page_size, 50), 1), 200)
  ) p
$$;
revoke execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."collection_entries"(uuid, text, text, integer) to authenticated, service_role;

-- The ids of a collection's records the caller can read, in rank order, at
-- most max_ids (default 500, up to 1000): a saved view's "in list" filter.
create or replace function "better_supabase"."collection_subject_ids"(collection uuid, max_ids integer)
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(array_agg(p.id order by p.rank, p.id), '{}')
  from (
    select e."subject_id" collate "C" as id, e."rank" as rank
    from "better_supabase"."subject_collection_entries" e
    where e."collection_id" = collection_subject_ids.collection
    order by e."rank", e."subject_id" collate "C"
    limit least(greatest(coalesce(collection_subject_ids.max_ids, 500), 1), 1000)
  ) p
$$;
revoke execute on function "better_supabase"."collection_subject_ids"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."collection_subject_ids"(uuid, integer) to authenticated, service_role;

-- The active collections the caller sees that hold a record, by name.
create or replace function "better_supabase"."collections_of"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x."id",
    'organizationId', x."org_id",
    'subjectType', x."subject_type",
    'scope', x."scope",
    'ownerId', x."owner_id",
    'teamId', x."team_id",
    'name', x."name",
    'description', x."description",
    'archivedAt', x."archived_at",
    'createdBy', x."created_by",
    'createdAt', x."created_at",
    'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."subject_collections" x
  join "better_supabase"."subject_collection_entries" e on e."collection_id" = x."id"
  where e."subject_type" = collections_of.subject_type
    and e."subject_id" = collections_of.subject_id
    and x."archived_at" is null
$$;
revoke execute on function "better_supabase"."collections_of"(text, text) from public, anon;
grant execute on function "better_supabase"."collections_of"(text, text) to authenticated, service_role;

-- Stars a record the caller can read, at the end of their favorites. A
-- record already starred keeps its place.
create or replace function "better_supabase"."star_subject"(tenant uuid, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_last text;
  v_rank text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'a star needs a signed-in user' using errcode = '22023', hint = 'FAVORITE_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', star_subject.tenant, 'collections.read'), false) then
    raise exception 'not allowed to star records' using errcode = '42501', hint = 'FAVORITE_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'FAVORITE_SUBJECT_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id
  ) then
    select max(f."rank") into v_last from "better_supabase"."collection_favorites" f
      where f."user_id" = v_user and f."org_id" = star_subject.tenant;
    v_rank := case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end;
    insert into "better_supabase"."collection_favorites" ("user_id", "org_id", "subject_type", "subject_id", "rank")
    values (v_user, star_subject.tenant, star_subject.subject_type, star_subject.subject_id, v_rank)
    on conflict ("user_id", "subject_type", "subject_id") do nothing;
  end if;
  return (select jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."org_id",
      'rank', f."rank",
      'starredAt', f."created_at") from "better_supabase"."collection_favorites" f
    where f."user_id" = v_user and f."subject_type" = star_subject.subject_type and f."subject_id" = star_subject.subject_id);
end;
$$;
revoke execute on function "better_supabase"."star_subject"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."star_subject"(uuid, text, text) to authenticated, service_role;

create or replace function "better_supabase"."unstar_subject"(subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."collection_favorites" f
  where f."user_id" = auth.uid() and f."subject_type" = unstar_subject.subject_type and f."subject_id" = unstar_subject.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."unstar_subject"(text, text) from public, anon;
grant execute on function "better_supabase"."unstar_subject"(text, text) to authenticated, service_role;

create or replace function "better_supabase"."rank_star"(subject_type text, subject_id text, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if rank_star.rank is null or rank_star.rank !~ '^[0-9A-Za-z]*[1-9A-Za-z]$' then
    raise exception 'not a rank key' using errcode = '22023', hint = 'FAVORITE_RANK_INVALID';
  end if;
  update "better_supabase"."collection_favorites" f set "rank" = rank_star.rank
  where f."user_id" = auth.uid() and f."subject_type" = rank_star.subject_type and f."subject_id" = rank_star.subject_id;
  return found;
end;
$$;
revoke execute on function "better_supabase"."rank_star"(text, text, text) from public, anon;
grant execute on function "better_supabase"."rank_star"(text, text, text) to authenticated, service_role;

-- The caller's stars in a tenant in sidebar order, with each record's title
-- and URL: every subject type when subject_type is null.
create or replace function "better_supabase"."starred_subjects"(tenant uuid, subject_type text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'subjectType', f."subject_type",
      'subjectId', f."subject_id",
      'organizationId', f."org_id",
      'rank', f."rank",
      'starredAt', f."created_at") || jsonb_build_object(
      'title', "better_supabase"."subject_title"(f."subject_type", f."subject_id"),
      'url', "better_supabase"."subject_url"(f."subject_type", f."subject_id"))
    order by f."rank", f."subject_type", f."subject_id" collate "C"), '[]'::jsonb)
  from "better_supabase"."collection_favorites" f
  where f."user_id" = (select auth.uid())
    and f."org_id" = starred_subjects.tenant
    and (starred_subjects.subject_type is null or f."subject_type" = starred_subjects.subject_type)
$$;
revoke execute on function "better_supabase"."starred_subjects"(uuid, text) from public, anon;
grant execute on function "better_supabase"."starred_subjects"(uuid, text) to authenticated, service_role;

-- Saves a record the caller can read for later. Saving it again replaces the
-- note and reminder and reopens a completed item.
create or replace function "better_supabase"."upsert_for_later"(tenant uuid, subject_type text, subject_id text, note text default null, remind_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_note text := nullif(btrim(upsert_for_later.note), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'saving for later needs a signed-in user' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if not coalesce(better_supabase.can('tenant', upsert_for_later.tenant, 'collections.read'), false) then
    raise exception 'not allowed to save records' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  if not false then
    raise exception 'the record is unknown or not readable in this organization' using errcode = '42501', hint = 'SAVED_ITEM_SUBJECT_FORBIDDEN';
  end if;
  if length(v_note) > 1000 then
    raise exception 'a note holds at most 1000 characters' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  if upsert_for_later.remind_at is not null and upsert_for_later.remind_at <= now() then
    raise exception 'the reminder time must be in the future' using errcode = '22023', hint = 'SAVED_ITEM_INVALID';
  end if;
  insert into "better_supabase"."saved_items" ("user_id", "org_id", "subject_type", "subject_id", "note", "remind_at")
  values (v_user, upsert_for_later.tenant, upsert_for_later.subject_type, upsert_for_later.subject_id, v_note, upsert_for_later.remind_at)
  on conflict ("user_id", "subject_type", "subject_id") do update
    set "note" = excluded."note",
      "remind_at" = excluded."remind_at",
      "reminded_at" = null,
      "completed_at" = null;
  return (select jsonb_build_object(
      'id', s."id",
      'organizationId', s."org_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") from "better_supabase"."saved_items" s
    where s."user_id" = v_user and s."subject_type" = upsert_for_later.subject_type and s."subject_id" = upsert_for_later.subject_id);
end;
$$;
revoke execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."upsert_for_later"(uuid, text, text, text, timestamptz) to authenticated, service_role;

-- Marks one of the caller's saved items completed, or open again with
-- completed false.
create or replace function "better_supabase"."complete_saved_item"(item uuid, completed boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "better_supabase"."saved_items" s
    set "completed_at" = case when complete_saved_item.completed then coalesce(s."completed_at", now()) end
    where s."id" = complete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."complete_saved_item"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."complete_saved_item"(uuid, boolean) to authenticated, service_role;

create or replace function "better_supabase"."delete_saved_item"(item uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."saved_items" s
    where s."id" = delete_saved_item.item and s."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."delete_saved_item"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_saved_item"(uuid) to authenticated, service_role;

-- The caller's saved items in a tenant, the newest first, with each record's
-- title and URL: the open ones, or the completed ones with completed true.
create or replace function "better_supabase"."list_saved_items"(tenant uuid, completed boolean default false, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(item order by created_at desc, id desc), '[]'::jsonb)
  from (
    select s."created_at" as created_at, s."id" as id, jsonb_build_object(
      'id', s."id",
      'organizationId', s."org_id",
      'userId', s."user_id",
      'subjectType', s."subject_type",
      'subjectId', s."subject_id",
      'note', s."note",
      'remindAt', s."remind_at",
      'remindedAt', s."reminded_at",
      'completedAt', s."completed_at",
      'createdAt', s."created_at") || jsonb_build_object(
        'title', "better_supabase"."subject_title"(s."subject_type", s."subject_id"),
        'url', "better_supabase"."subject_url"(s."subject_type", s."subject_id")) as item
    from "better_supabase"."saved_items" s
    where s."user_id" = (select auth.uid())
      and s."org_id" = list_saved_items.tenant
      and (s."completed_at" is not null) = coalesce(list_saved_items.completed, false)
      and (list_saved_items.before is null
        or (s."created_at", s."id") < (list_saved_items.before, coalesce(list_saved_items.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
    order by s."created_at" desc, s."id" desc
    limit least(greatest(coalesce(list_saved_items.max_rows, 50), 1), 200)
  ) page
$$;
revoke execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_saved_items"(uuid, boolean, timestamptz, uuid, integer) to authenticated, service_role;

-- Service role. Claims the open saved items whose reminder time has passed,
-- records saved_item.reminded for each and returns them. A claimed item is not
-- returned again until it is saved with a new reminder.
create or replace function "better_supabase"."remind_due_saved_items"(max_rows integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."saved_items"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not auth.role() = 'service_role' then
    raise exception 'only the service role sends saved item reminders' using errcode = '42501', hint = 'SAVED_ITEM_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."saved_items" s set "reminded_at" = now()
    where s."id" in (
      select d."id" from "better_supabase"."saved_items" d
      where d."remind_at" <= now() and d."reminded_at" is null and d."completed_at" is null
      order by d."remind_at", d."id"
      limit least(greatest(coalesce(remind_due_saved_items.max_rows, 100), 1), 500)
      for update skip locked
    )
    returning s.*
  loop
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', v_row."id",
      'organizationId', v_row."org_id",
      'userId', v_row."user_id",
      'subjectType', v_row."subject_type",
      'subjectId', v_row."subject_id",
      'note', v_row."note",
      'remindAt', v_row."remind_at",
      'remindedAt', v_row."reminded_at",
      'completedAt', v_row."completed_at",
      'createdAt', v_row."created_at"));
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."remind_due_saved_items"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."remind_due_saved_items"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."subject_collections" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collections" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collections" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collections" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."subject_collection_entries" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."subject_collection_entries" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."subject_collection_entries" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."subject_collection_entries" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."collection_favorites" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."collection_favorites" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."collection_favorites" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."collection_favorites" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."saved_items" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('collections.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."saved_items" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."saved_items" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."saved_items" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "subject_collection_entries_tenant_idx" on "better_supabase"."subject_collection_entries" ("org_id");
create index "collection_favorites_tenant_idx" on "better_supabase"."collection_favorites" ("org_id");
create index "saved_items_tenant_idx" on "better_supabase"."saved_items" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."subject_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_103_collections.sql
-- better-supabase module: collections
-- @bsb-block-data collections
-- @bsb-hash sha256:5cfc756ef45516c641430f0bc9a3e1bbf70862c367e4ff02a7bddb4e6079f24f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('collections', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
