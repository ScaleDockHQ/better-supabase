-- ==== alone: schema supabase/schemas/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block knowledge@11 managed
-- @bsb-hash sha256:f1b483e1eed5a1a18b07a85e8e326488213383187eaf119b5d38cc36064260e1
-- Documents and chunks for retrieval with an embedding and a tsvector each, scoped to an organization, agent, project, chat, user or record (subject) and grouped into collections with a visibility, a priority and grants, plus system documents shared with every tenant; hybrid search with reciprocal rank fusion, chunks that keep their embedding when unchanged, and an embed job per document when jobs is installed. With ai-files and jobs, queue_knowledge_file ingests a file through a job.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Collections group documents. automatic ones show up in every search of
-- their tenant, restricted ones only for their grants and admins, disabled
-- ones in no search. A collection without a tenant is a system collection.
-- audience says who its documents may be quoted to: a search names the
-- audiences it answers for and reads no other collection.
create table "better_supabase"."knowledge_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_knowledge_collections_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text,
  "visibility" text not null default 'automatic' constraint bsb_knowledge_collections_visibility_check check ("visibility" in ('automatic', 'restricted', 'disabled')),
  "audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check check ("audience" ~ '^[a-z0-9][a-z0-9_-]{0,49}$'),
  "priority" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index knowledge_collections_name_key on "better_supabase"."knowledge_collections" ("tenant_id", "name") nulls not distinct;
create index knowledge_collections_created_by_idx on "better_supabase"."knowledge_collections" ("created_by");
alter table "better_supabase"."knowledge_collections" enable row level security;
revoke all on "better_supabase"."knowledge_collections" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_collections" to authenticated;
grant all on "better_supabase"."knowledge_collections" to service_role;

create table "better_supabase"."knowledge_collection_grants" (
  "collection_id" uuid not null references "better_supabase"."knowledge_collections" ("id") on delete cascade,
  "tenant_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "created_at" timestamptz not null default now(),
  constraint bsb_knowledge_collection_grants_check check (("user_id" is null) <> ("team_id" is null))
);
create unique index knowledge_collection_grants_key on "better_supabase"."knowledge_collection_grants" ("collection_id", "user_id", "team_id") nulls not distinct;
create index knowledge_collection_grants_user_idx on "better_supabase"."knowledge_collection_grants" ("user_id") where "user_id" is not null;
create index knowledge_collection_grants_tenant_idx on "better_supabase"."knowledge_collection_grants" ("tenant_id") where "tenant_id" is not null;
alter table "better_supabase"."knowledge_collection_grants" enable row level security;
revoke all on "better_supabase"."knowledge_collection_grants" from public, anon, authenticated;
grant all on "better_supabase"."knowledge_collection_grants" to service_role;

-- Security definer, so the documents policy can check grants the caller
-- can't select.
create or replace function "better_supabase"."knowledge_collection_readable"(collection_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."knowledge_collections" c
    where c."id" = knowledge_collection_readable.collection_id
      and (c."tenant_id" is null or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.read'), false))
      and (c."visibility" = 'automatic'
        or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (c."tenant_id" is not null and coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.manage'), false)))
        or exists (
          select 1 from "better_supabase"."knowledge_collection_grants" x
          where x."collection_id" = c."id" and (x."user_id" = auth.uid())
        ))
  )
$$;
revoke execute on function "better_supabase"."knowledge_collection_readable"(uuid) from public, anon;
grant execute on function "better_supabase"."knowledge_collection_readable"(uuid) to authenticated, service_role;
create policy bsb_knowledge_collections_read on "better_supabase"."knowledge_collections"
  for select to authenticated
  using ("better_supabase"."knowledge_collection_readable"("id"));

-- Creates a collection. A tenant's admins create its collections; only the
-- service role creates a system collection (tenant null).

create or replace function "better_supabase"."create_knowledge_collection"(
  tenant uuid,
  name text,
  description text default null,
  visibility text default 'automatic',
  priority integer default 0,
  audience text default 'internal'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_knowledge_collection.tenant is not null and coalesce(better_supabase.can('tenant', create_knowledge_collection.tenant, 'knowledge.manage'), false))) then
    raise exception 'only admins add knowledge collections' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_collection.visibility is null or create_knowledge_collection.visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', create_knowledge_collection.visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  if create_knowledge_collection.audience is null or create_knowledge_collection.audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', create_knowledge_collection.audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  insert into "better_supabase"."knowledge_collections" ("tenant_id", "name", "description", "visibility", "audience", "priority", "created_by")
  values (create_knowledge_collection.tenant, create_knowledge_collection.name, create_knowledge_collection.description, create_knowledge_collection.visibility, create_knowledge_collection.audience, coalesce(create_knowledge_collection.priority, 0), auth.uid())
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) to authenticated, service_role;

-- Changes the name, description, visibility, audience or priority a patch names.
create or replace function "better_supabase"."update_knowledge_collection"(collection_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_visibility text := coalesce(update_knowledge_collection.patch ->> 'visibility', 'automatic');
  v_audience text := update_knowledge_collection.patch ->> 'audience';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = update_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', update_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if update_knowledge_collection.patch ? 'visibility' then
  if v_visibility is null or v_visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', v_visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  end if;
  if update_knowledge_collection.patch ? 'audience' then
  if v_audience is null or v_audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', v_audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  end if;
  update "better_supabase"."knowledge_collections" x set
    "name" = coalesce(update_knowledge_collection.patch ->> 'name', x."name"),
    "description" = case when update_knowledge_collection.patch ? 'description' then update_knowledge_collection.patch ->> 'description' else x."description" end,
    "visibility" = case when update_knowledge_collection.patch ? 'visibility' then v_visibility else x."visibility" end,
    "audience" = case when update_knowledge_collection.patch ? 'audience' then v_audience else x."audience" end,
    "priority" = coalesce((update_knowledge_collection.patch ->> 'priority')::integer, x."priority"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) to authenticated, service_role;

-- Deletes a collection; its documents stay, without a collection.
create or replace function "better_supabase"."delete_knowledge_collection"(collection_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = delete_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', delete_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  delete from "better_supabase"."knowledge_collections" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_collection"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant, system ones included,
-- highest priority first.
create or replace function "better_supabase"."list_knowledge_collections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."priority" desc, x."name"), '[]')
  from "better_supabase"."knowledge_collections" x
  where x."tenant_id" = list_knowledge_collections.tenant or x."tenant_id" is null
$$;
revoke execute on function "better_supabase"."list_knowledge_collections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collections"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant as a keyset page (ADR 1077),
-- system ones included, highest priority first. filters is { visibility (a
-- value or a list), search (name, description), sort (priority, name,
-- createdAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. audience filters like visibility.
create or replace function "better_supabase"."page_knowledge_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_collections.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility', 'audience') then
      raise exception 'facet is one of visibility, audience' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text when 'audience' then (x."audience")::text end) as v
      from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('priority', 'name', 'createdAt') then
    raise exception 'sort is one of priority, name, createdAt' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller can read, or null.
create or replace function "better_supabase"."get_knowledge_collection"(collection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_collections" x where x."id" = get_knowledge_collection.collection_id
$$;
revoke execute on function "better_supabase"."get_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_collection"(uuid) to authenticated, service_role;

-- Grants a user or a team a restricted collection, or revokes it. Returns
-- whether anything changed. The grant keeps the collection's tenant.
create or replace function "better_supabase"."set_knowledge_collection_grant"(collection_id uuid, user_id uuid default null, team_id text default null, granted boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = set_knowledge_collection_grant.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', set_knowledge_collection_grant.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if (set_knowledge_collection_grant.user_id is null) = (set_knowledge_collection_grant.team_id is null) then
    raise exception 'name a user or a team' using errcode = '22023', hint = 'KNOWLEDGE_GRANT';
  end if;
  if set_knowledge_collection_grant.granted then
    insert into "better_supabase"."knowledge_collection_grants" ("collection_id", "tenant_id", "user_id", "team_id")
    values (v_row."id", v_row."tenant_id", set_knowledge_collection_grant.user_id, set_knowledge_collection_grant.team_id)
    on conflict do nothing;
  else
    delete from "better_supabase"."knowledge_collection_grants" x
    where x."collection_id" = v_row."id"
      and x."user_id" is not distinct from set_knowledge_collection_grant.user_id
      and x."team_id" is not distinct from set_knowledge_collection_grant.team_id;
  end if;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) to authenticated, service_role;

-- The grants of a collection, for its admins.
create or replace function "better_supabase"."list_knowledge_collection_grants"(collection_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = list_knowledge_collection_grants.collection_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', list_knowledge_collection_grants.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('user_id', x."user_id", 'team_id', x."team_id", 'created_at', x."created_at") order by x."created_at"), '[]')
    from "better_supabase"."knowledge_collection_grants" x where x."collection_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) to authenticated, service_role;

-- Documents for retrieval: uploaded files, pasted text and synced rows, split
-- into chunks with an embedding and a tsvector each. The app chunks and
-- embeds; the database stores, scopes and searches.
create table "better_supabase"."knowledge_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "owner_id" uuid references auth.users (id) on delete cascade,
  "scope" text not null default 'user' constraint bsb_knowledge_documents_scope_check check ("scope" in ('organization', 'agent', 'project', 'chat', 'user', 'subject')),
  "scope_id" uuid,
  "file_id" uuid,
  "title" text not null constraint bsb_knowledge_documents_title_check check (length("title") >= 1 and length("title") <= 500),
  "source" text,
  "metadata" jsonb not null default '{}' constraint bsb_knowledge_documents_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "status" text not null default 'pending' constraint bsb_knowledge_documents_status_check check ("status" in ('pending', 'ready', 'failed')),
  "error" text,
  "chunk_count" integer not null default 0,
  "embedding_model" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_knowledge_documents_check check (("scope" in ('organization', 'subject')) = ("scope_id" is null)),
  constraint bsb_knowledge_documents_system_check check ("tenant_id" is not null or ("scope" = 'organization' and "owner_id" is null))
);
alter table "better_supabase"."knowledge_documents" add column "collection_id" uuid references "better_supabase"."knowledge_collections" ("id") on delete set null;
alter table "better_supabase"."knowledge_documents" add column "subject_type" text constraint bsb_knowledge_documents_subject_type_check check (length("subject_type") >= 1 and length("subject_type") <= 100);
alter table "better_supabase"."knowledge_documents" add column "subject_id" text constraint bsb_knowledge_documents_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200);
alter table "better_supabase"."knowledge_documents" add constraint bsb_knowledge_documents_subject_check check (("scope" = 'subject') = ("subject_type" is not null and "subject_id" is not null));
create index knowledge_documents_subject_idx on "better_supabase"."knowledge_documents" ("subject_type", "subject_id") where "subject_type" is not null;
create index knowledge_documents_tenant_idx on "better_supabase"."knowledge_documents" ("tenant_id", "scope", "scope_id");
create index knowledge_documents_owner_idx on "better_supabase"."knowledge_documents" ("owner_id") where "owner_id" is not null;
create index knowledge_documents_collection_idx on "better_supabase"."knowledge_documents" ("collection_id") where "collection_id" is not null;
create index knowledge_documents_file_idx on "better_supabase"."knowledge_documents" ("file_id") where "file_id" is not null;
create index knowledge_documents_pending_idx on "better_supabase"."knowledge_documents" ("updated_at") where "status" = 'pending';
alter table "better_supabase"."knowledge_documents" enable row level security;
revoke all on "better_supabase"."knowledge_documents" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_documents" to authenticated;
grant all on "better_supabase"."knowledge_documents" to service_role;
create policy bsb_knowledge_documents_read on "better_supabase"."knowledge_documents"
  for select to authenticated
  using (("tenant_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")));

-- A chunk is visible when its document is, so search inherits the scopes.
-- context is a prefix that places the chunk in its document (a title, a
-- heading path, a sentence a model wrote): the embedding and the full-text
-- index cover it with the content, and a hit returns it apart. language is the
-- text search configuration of the chunk, one of options.languages.
create table "better_supabase"."knowledge_chunks" (
  "document_id" uuid not null references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "idx" integer not null constraint bsb_knowledge_chunks_idx_check check ("idx" >= 0),
  "content" text not null constraint bsb_knowledge_chunks_content_check check (length("content") > 0),
  "context" text constraint bsb_knowledge_chunks_context_check check (length("context") <= 4000),
  "language" text not null default 'simple' constraint bsb_knowledge_chunks_language_check check ("language" in ('simple')),
  "token_count" integer,
  "embedding" extensions.vector(1536),
  "embedding_model" text,
  "embedding_hash" text,
  "metadata" jsonb not null default '{}',
  "tsv" tsvector generated always as (to_tsvector('simple'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end)) stored,
  primary key ("document_id", "idx")
);
create index knowledge_chunks_embedding_idx on "better_supabase"."knowledge_chunks" using hnsw ("embedding" extensions.vector_cosine_ops);
create index knowledge_chunks_tsv_idx on "better_supabase"."knowledge_chunks" using gin ("tsv");
create index knowledge_chunks_pending_idx on "better_supabase"."knowledge_chunks" ("document_id", "idx") where "embedding" is null;
alter table "better_supabase"."knowledge_chunks" enable row level security;
revoke all on "better_supabase"."knowledge_chunks" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_chunks" to authenticated;
grant all on "better_supabase"."knowledge_chunks" to service_role;
create policy bsb_knowledge_chunks_read on "better_supabase"."knowledge_chunks"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "document_id"));

-- Creates a document for the caller (or for owner, as the service role).
-- Organization and agent knowledge needs the manage permission. Only the
-- service role creates a system document (tenant null, organization scope).
-- A document joins a collection of its tenant, or a system collection.
-- Subject knowledge names a record (subject_type, subject_id) of the tenant
-- that the caller can read, and is read only by those who can read it.

create or replace function "better_supabase"."create_knowledge_document"(
  tenant uuid,
  title text,
  scope text default 'user',
  scope_id uuid default null,
  file_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then create_knowledge_document.owner else auth.uid() end;
  v_scope_id uuid := create_knowledge_document.scope_id;
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and (auth.uid() is null or create_knowledge_document.tenant is null or not coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.write'), false)) then
    raise exception 'you may not add knowledge here' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.tenant is null then
    v_owner := null;
  end if;
  if create_knowledge_document.collection_id is not null and not exists (
    select 1 from "better_supabase"."knowledge_collections" kc
    where kc."id" = create_knowledge_document.collection_id
      and (kc."tenant_id" is null or kc."tenant_id" = create_knowledge_document.tenant)
      and "better_supabase"."knowledge_collection_readable"(kc."id")
  ) then
    raise exception 'collection % not found', create_knowledge_document.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if create_knowledge_document.scope in ('organization', 'agent') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.manage'), false)) then
    raise exception 'only admins add % knowledge', create_knowledge_document.scope using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.scope = 'user' then
    v_scope_id := coalesce(v_scope_id, v_owner);
    if v_scope_id is null or v_scope_id is distinct from v_owner then
      raise exception 'user knowledge belongs to its owner' using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
    end if;
  end if;
  if create_knowledge_document.scope is null
    or create_knowledge_document.scope not in ('organization', 'agent', 'project', 'chat', 'user')
    or (create_knowledge_document.scope in ('organization', 'subject')) <> (v_scope_id is null) then
    raise exception '% knowledge needs %', create_knowledge_document.scope, case when create_knowledge_document.scope in ('organization', 'subject') then 'no scope_id' else 'a scope_id' end using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
  end if;
  if (create_knowledge_document.scope = 'subject') <> (create_knowledge_document.subject_type is not null and create_knowledge_document.subject_id is not null)
    or (create_knowledge_document.scope <> 'subject' and (create_knowledge_document.subject_type is not null or create_knowledge_document.subject_id is not null)) then
    raise exception 'subject knowledge needs subject_type and subject_id, and other scopes neither' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if create_knowledge_document.scope = 'chat' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or false) then
    raise exception 'chat % not found', v_scope_id using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "better_supabase"."knowledge_documents" ("tenant_id", "owner_id", "scope", "scope_id", "file_id", "title", "collection_id", "source", "metadata", "subject_type", "subject_id")
  values (create_knowledge_document.tenant, v_owner, create_knowledge_document.scope, v_scope_id, create_knowledge_document.file_id, create_knowledge_document.title, create_knowledge_document.collection_id, create_knowledge_document.source, coalesce(create_knowledge_document.metadata, '{}'), create_knowledge_document.subject_type, create_knowledge_document.subject_id)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) to authenticated, service_role;

-- Replaces a document's chunks. A chunk whose text is unchanged keeps its
-- embedding unless the model changed; the rest wait for the embed job.
-- chunks is a list of {content, context, language, tokens, metadata}, or
-- {"items": list}. A chunk whose context changed is embedded again, since its
-- vector covers the context.
create or replace function "better_supabase"."write_knowledge_chunks"(document_id uuid, chunks jsonb, model text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
  v_count integer;
  v_keep boolean;
  v_items jsonb := case when jsonb_typeof(write_knowledge_chunks.chunks) = 'object' then write_knowledge_chunks.chunks -> 'items' else write_knowledge_chunks.chunks end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = write_knowledge_chunks.document_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    raise exception 'document % not found', document_id using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;
  if coalesce(jsonb_typeof(v_items), '') <> 'array' or jsonb_array_length(v_items) > 10000 then
    raise exception 'chunks must be an array of at most 10000 chunks' using errcode = '22023', hint = 'KNOWLEDGE_CHUNKS';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_items) e
    where e.value ->> 'language' is not null and e.value ->> 'language' not in ('simple')
  ) then
    raise exception 'a chunk names a language outside options.languages' using errcode = '22023', hint = 'KNOWLEDGE_LANGUAGE';
  end if;
  v_count := jsonb_array_length(v_items);
  v_keep := write_knowledge_chunks.model is not distinct from v_row."embedding_model" or write_knowledge_chunks.model is null;
  insert into "better_supabase"."knowledge_chunks" as t ("document_id", "idx", "content", "context", "language", "token_count", "metadata")
  select v_row."id", (e.ord - 1)::integer, e.value ->> 'content', nullif(e.value ->> 'context', ''), coalesce(e.value ->> 'language', 'simple'), (e.value ->> 'tokens')::integer, coalesce(e.value -> 'metadata', '{}')
  from jsonb_array_elements(v_items) with ordinality e(value, ord)
  on conflict ("document_id", "idx") do update set
    "content" = excluded."content",
    "context" = excluded."context",
    "language" = excluded."language",
    "token_count" = excluded."token_count",
    "metadata" = excluded."metadata",
    "embedding" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding" end,
    "embedding_model" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_model" end,
    "embedding_hash" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_hash" end;
  delete from "better_supabase"."knowledge_chunks" x where x."document_id" = v_row."id" and x."idx" >= v_count;
  update "better_supabase"."knowledge_documents" x set
    "status" = case when exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is null) then 'pending' else 'ready' end,
    "error" = null,
    "chunk_count" = v_count,
    "embedding_model" = coalesce(write_knowledge_chunks.model, x."embedding_model"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'pending' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) to authenticated, service_role;

create or replace function "better_supabase"."get_knowledge_document"(document_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_documents" x where x."id" = get_knowledge_document.document_id
$$;
revoke execute on function "better_supabase"."get_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_document"(uuid) to authenticated, service_role;

-- The documents the caller can read in a tenant, newest first. With a
-- collection, its documents, system ones included. With a record, the
-- subject knowledge about it.

create or replace function "better_supabase"."list_knowledge_documents"(
  tenant uuid,
  scope text default null,
  scope_id uuid default null,
  max_rows integer default 100,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."created_at" desc), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y
    where (y."tenant_id" = list_knowledge_documents.tenant or (y."tenant_id" is null and list_knowledge_documents.collection_id is not null))
      and (list_knowledge_documents.collection_id is null or y."collection_id" = list_knowledge_documents.collection_id)
      and (list_knowledge_documents.scope is null or y."scope" = list_knowledge_documents.scope)
      and (list_knowledge_documents.scope_id is null or y."scope_id" = list_knowledge_documents.scope_id)
      and (list_knowledge_documents.subject_type is null or y."subject_type" = list_knowledge_documents.subject_type)
      and (list_knowledge_documents.subject_id is null or y."subject_id" = list_knowledge_documents.subject_id)
    order by y."created_at" desc
    limit least(greatest(list_knowledge_documents.max_rows, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) to authenticated, service_role;

-- The documents the caller can read in a tenant as a keyset page (ADR 1077).
-- filters is { collectionId (one uuid), scopeId (one uuid), subjectType, subjectId,
-- scope (a value or a list), status (a value or a list), search (title), sort
-- (createdAt, title), direction, facet, count, limit, after, paged,
-- total, totalCap }. With a collection, its documents, system ones included.
create or replace function "better_supabase"."page_knowledge_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_collection text := nullif(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters #>> '{collectionId,0}' else v_filters ->> 'collectionId' end, '');
  v_scope_id text := nullif(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters #>> '{scopeId,0}' else v_filters ->> 'scopeId' end, '');
  v_subject_type text := nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '');
  v_subject_id text := nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '');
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
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters -> 'collectionId' when jsonb_typeof(v_filters -> 'collectionId') in ('string', 'number') then jsonb_build_array(v_filters -> 'collectionId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') or exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters -> 'scopeId' when jsonb_typeof(v_filters -> 'scopeId') in ('string', 'number') then jsonb_build_array(v_filters -> 'scopeId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'collectionId and scopeId are uuids' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('scope', 'status') then
      raise exception 'facet is one of scope, status' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'scope' then (x."scope")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'title') then
    raise exception 'sort is one of createdAt, title' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_knowledge_document"(document_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = delete_knowledge_document.document_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    return false;
  end if;
  delete from "better_supabase"."knowledge_documents" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_document"(uuid) to authenticated, service_role;

-- Hybrid search over the chunks the caller can read: the vector and the
-- full-text rankings fused with reciprocal rank fusion (k = 60), or their
-- scores with text_weight. Up to
-- 10000 searched chunks are all compared. More go through the index, whose
-- iterative scan gives up after hnsw.max_scan_tuples rows of every tenant, so
-- they are compared as well when it finds too few. scopes is a
-- list of {"scope", "id"} objects ({"scope": "subject", "type", "id"} for a
-- record), or {"items": list}; null searches every scope. collections limits it to those collections. System documents count
-- in every tenant, disabled collections in none, and a collection with a
-- higher priority ranks its chunks first, or ranks them by score alone when
-- priority_order is false.
-- audiences names who the answer is for. Only collections with one of those
-- audiences are read, and a document outside any collection counts as
-- 'internal'. The filter holds for every caller, the service role
-- included, and a search that names no audience fails with
-- KNOWLEDGE_AUDIENCE_REQUIRED.
-- The text half matches a chunk that holds any term of the query, in the
-- chunk's own language, and ranks by cover density. With a query embedding a
-- text hit needs at least half of the terms. Stop words of every configured
-- language are dropped from the query first.
-- Returns a JSON array of {document_id, idx, chunk_id, organization_id,
-- collection_id, content, context, language, metadata, title, source, score,
-- similarity}; chunk_id is the document id and idx joined by '#', and organization_id is null for a
-- system document. similarity is the cosine similarity to the query
-- embedding, or null when the chunk has no vector of the query's model; a hit
-- whose similarity is known and below min_similarity is dropped. neighbours
-- adds to each hit the chunks up to that many places before and after it in
-- its document, as {idx, chunk_id, content}, at most 5 each way.
-- text_weight fuses scores instead of ranks when the search has a query
-- embedding: score is the similarity plus text_weight (0 to 1) times the share
-- of the query's terms the chunk holds. Rank fusion lets the best text hit
-- pass a closer vector hit; score fusion keeps the vector order unless the
-- text difference outweighs the similarity difference.
-- The custom plan setting lets the planner fold the null
-- collections parameter, so the collection filter can use its index. A
-- query embedding needs the model that made it: only chunks of documents
-- embedded by that model are compared, since vectors of two models live in
-- different spaces. ef_search sets hnsw.ef_search for this call: a higher value
-- finds more of the true neighbours and takes longer.

create or replace function "better_supabase"."knowledge_search"(
  tenant uuid,
  query_embedding extensions.vector default null,
  query_text text default null,
  scopes jsonb default null,
  k integer default 8,
  filter jsonb default null,
  collections uuid[] default null,
  priority_order boolean default true,
  model text default null,
  ef_search integer default null,
  audiences text[] default null,
  min_similarity double precision default null,
  neighbours integer default 0,
  text_weight double precision default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
set plan_cache_mode = force_custom_plan
as $$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_neighbours integer := least(greatest(coalesce(knowledge_search.neighbours, 0), 0), 5);
  v_text_weight double precision := case when knowledge_search.query_embedding is not null and knowledge_search.text_weight is not null then least(greatest(knowledge_search.text_weight, 0), 1) end;
  v_rows jsonb;
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if coalesce(cardinality(knowledge_search.audiences), 0) = 0 then
    raise exception 'a knowledge search names the audiences it answers for' using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE_REQUIRED';
  end if;
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(knowledge_search.ef_search, 1), 1000)::text, true);
  end if;
  with docs as materialized (
    select x."id" as id, x."tenant_id" as doc_tenant, x."title" as title, x."source" as source, x."collection_id" as collection_id, x."embedding_model" as model, x."chunk_count" as chunks, coalesce((select kc."priority" from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id"), 0) as priority from "better_supabase"."knowledge_documents" x
    where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter)
  ),
  index_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
    from "better_supabase"."knowledge_chunks" t
    where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter) and x."embedding_model" = knowledge_search.model)
      and (select coalesce(sum(docs.chunks), 0) from docs where docs.model = knowledge_search.model) > 10000
    order by t."embedding" operator(extensions.<=>) knowledge_search.query_embedding
    limit v_candidates
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= v_candidates
    union all
    select * from (
      select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
      from "better_supabase"."knowledge_chunks" t
      where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" = any(array(select docs.id from docs where docs.model = knowledge_search.model))
      order by (t."embedding" operator(extensions.<=>) knowledge_search.query_embedding) + 0
      limit v_candidates
    ) e where (select count(*) from index_hits) < v_candidates
  ),
  vector_ranked as (
    select h.document_id, h.idx, h.distance, row_number() over (order by h.distance, h.document_id, h.idx) as rank from vector_hits h
  ),
  terms as materialized (
    select w.term
    from unnest(tsvector_to_array(to_tsvector('simple'::regconfig, coalesce(knowledge_search.query_text, '')))) w(term)
    where w.term !~ '[''\\]'
      and length(to_tsvector('simple'::regconfig, w.term)) > 0
  ),
  queries as materialized (
    select l.language,
      to_tsquery(l.config, string_agg('''' || terms.term || '''', ' | ')) as query,
      array_agg(to_tsquery(l.config, '''' || terms.term || '''')) as term_queries
    from terms cross join (values ('simple', 'simple'::regconfig)) l(language, config)
    group by l.language, l.config
  ),
  text_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, ts_rank_cd(t."tsv", q.query, 1) as text_score,
      held.terms::double precision / cardinality(q.term_queries) as coverage
    from "better_supabase"."knowledge_chunks" t join queries q on q.language = t."language"
    cross join lateral (
      select count(*) as terms from unnest(q.term_queries) term(query) where t."tsv" @@ term.query
    ) held
    where t."tsv" @@ q.query
      and t."document_id" in (select docs.id from docs)
      and (knowledge_search.query_embedding is null or held.terms * 2 >= cardinality(q.term_queries))
    order by text_score desc, document_id, idx
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, x.coverage, row_number() over (order by x.text_score desc, x.document_id, x.idx) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx, v.distance, coalesce(x.coverage, 0) as coverage,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as rank_score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  ),
  scored as (
    select f.document_id, f.idx, f.rank_score, f.coverage, t."document_id"::text || '#' || t."idx"::text as chunk_id, t."content" as content, t."context" as context, t."language" as language,
      t."metadata" as metadata, docs.title, docs.source, docs.collection_id, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority,
      case when knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model and docs.model = knowledge_search.model
        then (1 - coalesce(f.distance, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding))::double precision end as similarity
    from fused f
    join "better_supabase"."knowledge_chunks" t on t."document_id" = f.document_id and t."idx" = f.idx
    join docs on docs.id = f.document_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.chunk_id, 'organization_id', r.doc_tenant, 'collection_id', r.collection_id, 'content', r.content, 'context', r.context, 'language', r.language, 'metadata', r.metadata, 'title', r.title, 'source', r.source, 'score', r.score, 'similarity', r.similarity)
    || case when v_neighbours > 0 then jsonb_build_object('neighbours', (
      select coalesce(jsonb_agg(jsonb_build_object('idx', n."idx", 'chunk_id', n."document_id"::text || '#' || n."idx"::text, 'content', n."content") order by n."idx"), '[]')
      from "better_supabase"."knowledge_chunks" n
      where n."document_id" = r.document_id and n."idx" between r.idx - v_neighbours and r.idx + v_neighbours and n."idx" <> r.idx
    )) else '{}'::jsonb end
    order by r.rank_priority desc, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select s.*, (case when v_text_weight is null then s.rank_score else coalesce(s.similarity, 0) + v_text_weight * s.coverage end)::double precision as score
    from scored s
    where s.similarity is null or s.similarity >= coalesce(knowledge_search.min_similarity, -1)
    order by s.rank_priority desc, score desc, s.document_id, s.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) from public, anon;
grant execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) to authenticated, service_role;

-- How much of the true result the approximate index finds: takes a random
-- sample of stored chunks as queries, runs the vector part of
-- knowledge_search for each, and compares it with an exact search. recall_bps is the
-- average share of the k nearest chunks it found, worst_bps the lowest. A chunk
-- as near as the k-th counts, so duplicates don't lower it. index_used is false
-- for a tenant of up to 10000 chunks, which is searched exactly, and when
-- Postgres chose an exact plan by itself.
-- The exact half reads every chunk of the tenant, so run it off peak.
create or replace function "better_supabase"."probe_knowledge_recall"(tenant uuid default null, sample integer default 50, k integer default 8, ef_search integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    raise exception 'sample must be from 1 to 1000' using errcode = '22023', hint = 'KNOWLEDGE_INVALID';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(probe_knowledge_recall.ef_search, 1), 1000)::text, true);
  end if;
  for v_row in
    select t."document_id" as document_id, t."idx" as idx, t."embedding" as embedding, x."embedding_model" as model
    from "better_supabase"."knowledge_chunks" t join "better_supabase"."knowledge_documents" x on x."id" = t."document_id"
    where t."embedding" is not null and x."embedding_model" is not null and t."embedding_model" = x."embedding_model"
      and (x."tenant_id" = probe_knowledge_recall.tenant or x."tenant_id" is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      execute 'select ' || $query$(select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000$query$
        into v_index_used using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := v_index_used and position('embedding_idx' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with vector_hits as (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit $6
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$$;
revoke execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) to service_role;

-- The chunks of a document still waiting for an embedding, for the worker,
-- with the md5 of each content it passes back to set_knowledge_embeddings.
-- content is what the worker embeds: the chunk's context, a blank line and
-- its content, or the content alone.
create or replace function "better_supabase"."pending_knowledge_chunks"(document_id uuid, batch integer default 64)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('idx', x."idx", 'content', case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end, 'hash', md5(case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end)) order by x."idx"), '[]')
  from (
    select * from "better_supabase"."knowledge_chunks" y
    where y."document_id" = pending_knowledge_chunks.document_id and y."embedding" is null
    order by y."idx"
    limit least(greatest(pending_knowledge_chunks.batch, 1), 2048)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) to service_role;

-- Stores embeddings ([{"idx", "hash", "embedding"}], or {"items": list}) and marks the
-- document ready once no chunk is missing one. Returns how many chunks still wait.
-- hash is the md5 of the content that was embedded: a chunk rewritten since
-- then keeps waiting instead of taking a vector of its old text. Every
-- embedding is pinned to a model: the call names it unless the document
-- already has one, and a document keeps one model, so another model is
-- refused while chunks still hold vectors of the first (reembed clears them).
create or replace function "better_supabase"."set_knowledge_embeddings"(document_id uuid, embeddings jsonb, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer;
  v_model text;
  v_effective_model text;
  v_items jsonb := case when jsonb_typeof(set_knowledge_embeddings.embeddings) = 'object' then set_knowledge_embeddings.embeddings -> 'items' else set_knowledge_embeddings.embeddings end;
begin
  select x."embedding_model" into v_model from "better_supabase"."knowledge_documents" x where x."id" = set_knowledge_embeddings.document_id for update;
  v_effective_model := coalesce(set_knowledge_embeddings.model, v_model);
  if v_effective_model is null then
    raise exception 'embeddings need the model that made them' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  if set_knowledge_embeddings.model is not null and v_model is not null
    and set_knowledge_embeddings.model is distinct from v_model then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, v_model, set_knowledge_embeddings.model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  if exists (select 1 from "better_supabase"."knowledge_chunks" t where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is not null and t."embedding_model" is distinct from v_effective_model) then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, coalesce(v_model, 'another model'), v_effective_model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  update "better_supabase"."knowledge_chunks" t set
    "embedding" = (e.value ->> 'embedding')::extensions.vector(1536),
    "embedding_model" = v_effective_model,
    "embedding_hash" = e.value ->> 'hash'
  from jsonb_array_elements(coalesce(v_items, '[]')) e
  where t."document_id" = set_knowledge_embeddings.document_id and t."idx" = (e.value ->> 'idx')::integer
    and md5(case when t."context" is null then t."content" else t."context" || E'\n\n' || t."content" end) = e.value ->> 'hash';
  select count(*)::integer into v_remaining from "better_supabase"."knowledge_chunks" t
  where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is null;
  update "better_supabase"."knowledge_documents" x set
    "status" = case when v_remaining = 0 then 'ready' else x."status" end,
    "embedding_model" = v_effective_model,
    "updated_at" = now()
  where x."id" = set_knowledge_embeddings.document_id;
  return v_remaining;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) to service_role;

create or replace function "better_supabase"."fail_knowledge_document"(document_id uuid, error text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  update "better_supabase"."knowledge_documents" x set "status" = 'failed', "error" = left(fail_knowledge_document.error, 2000), "updated_at" = now()
  where x."id" = fail_knowledge_document.document_id
  returning true
$$;
revoke execute on function "better_supabase"."fail_knowledge_document"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_knowledge_document"(uuid, text) to service_role;

-- Documents waiting for embeddings, oldest first, for a drain without jobs.
create or replace function "better_supabase"."pending_knowledge_documents"(batch integer default 10)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x."id" order by x."updated_at"), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y where y."status" = 'pending'
    order by y."updated_at"
    limit least(greatest(pending_knowledge_documents.batch, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_documents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_documents"(integer) to service_role;

-- Clears the embeddings of a tenant's documents (all tenants when null)
-- that another model embedded, so the worker embeds them again.
create or replace function "better_supabase"."reembed_knowledge"(tenant uuid default null, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    update "better_supabase"."knowledge_documents" x set "status" = 'pending', "embedding_model" = reembed_knowledge.model, "updated_at" = now()
    where (reembed_knowledge.tenant is null or x."tenant_id" = reembed_knowledge.tenant)
      and (reembed_knowledge.model is null or x."embedding_model" is distinct from reembed_knowledge.model or exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is not null and p."embedding_model" is distinct from reembed_knowledge.model))
      and x."chunk_count" > 0
    returning x."id"
  loop
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null where t."document_id" = v_id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reembed_knowledge"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reembed_knowledge"(uuid, text) to service_role;

-- Counts distinct documents with at least one stored vector, grouped by
-- embedding model.
create or replace function "better_supabase"."count_knowledge_embedded_by_model"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object('model', m.model, 'documents', m.documents) order by m.model nulls last),
    '[]'::jsonb
  )
  from (
    select coalesce(t."embedding_model", x."embedding_model") as model,
      count(distinct x."id")::integer as documents
    from "better_supabase"."knowledge_documents" x
    join "better_supabase"."knowledge_chunks" t on t."document_id" = x."id"
    where t."embedding" is not null
      and (count_knowledge_embedded_by_model.tenant is null or x."tenant_id" = count_knowledge_embedded_by_model.tenant)
    group by 1
  ) m
$$;
revoke execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) to service_role;

-- Clears stored vectors matching source_model (or not matching target_model
-- when source_model is null) in one transaction and returns { documents, chunks }.
-- Retries are no-ops because only chunks with stored vectors are updated.
create or replace function "better_supabase"."invalidate_knowledge_embeddings"(
  tenant uuid default null,
  source_model text default null,
  target_model text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_ids uuid[];
  v_id uuid;
  v_documents integer := 0;
  v_chunks integer := 0;
begin
  with cleared as (
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null
    from "better_supabase"."knowledge_documents" x
    where t."document_id" = x."id"
      and t."embedding" is not null
      and (invalidate_knowledge_embeddings.tenant is null or x."tenant_id" = invalidate_knowledge_embeddings.tenant)
      and (
        (invalidate_knowledge_embeddings.source_model is not null and coalesce(t."embedding_model", x."embedding_model") = invalidate_knowledge_embeddings.source_model)
        or (invalidate_knowledge_embeddings.source_model is null and (invalidate_knowledge_embeddings.target_model is null or coalesce(t."embedding_model", x."embedding_model") is distinct from invalidate_knowledge_embeddings.target_model))
      )
    returning t."document_id" as document_id
  ),
  affected as (
    select distinct document_id from cleared
  ),
  updated as (
    update "better_supabase"."knowledge_documents" x set
      "status" = 'pending',
      "embedding_model" = invalidate_knowledge_embeddings.target_model,
      "updated_at" = now()
    from affected a
    where x."id" = a.document_id
    returning x."id" as id
  )
  select array(select id from updated), (select count(*)::integer from cleared)
  into v_ids, v_chunks;
  v_documents := coalesce(cardinality(v_ids), 0);
  return jsonb_build_object('documents', v_documents, 'chunks', v_chunks);
end;
$$;
revoke execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) to service_role;
-- When a document was last reviewed, by whom, and how often it should be.
create table "better_supabase"."knowledge_document_reviews" (
  "document_id" uuid primary key references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "tenant_id" uuid,
  "reviewed_at" timestamptz,
  "reviewed_by" uuid references auth.users (id) on delete set null,
  "review_every_days" integer constraint bsb_knowledge_document_reviews_review_every_days_check check ("review_every_days" >= 1 and "review_every_days" <= 3650),
  "created_at" timestamptz not null default now()
);
create index "knowledge_document_reviews_tenant_idx" on "better_supabase"."knowledge_document_reviews" ("tenant_id");
create index "knowledge_document_reviews_reviewed_by_idx" on "better_supabase"."knowledge_document_reviews" ("reviewed_by") where "reviewed_by" is not null;
alter table "better_supabase"."knowledge_document_reviews" enable row level security;
revoke all on "better_supabase"."knowledge_document_reviews" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_document_reviews" to authenticated;
grant all on "better_supabase"."knowledge_document_reviews" to service_role;
create policy bsb_knowledge_document_reviews_read on "better_supabase"."knowledge_document_reviews"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"));

-- One vote per reader and document. A not helpful vote names a reason.
create table "better_supabase"."knowledge_feedback" (
  "document_id" uuid not null references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "tenant_id" uuid,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "helpful" boolean not null,
  "reason" text constraint bsb_knowledge_feedback_reason_check check ("reason" in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other')),
  "comment" text constraint bsb_knowledge_feedback_comment_check check (length("comment") <= 2000),
  "created_at" timestamptz not null default now(),
  primary key ("document_id", "user_id"),
  constraint bsb_knowledge_feedback_vote_check check ("helpful" or "reason" is not null)
);
create index "knowledge_feedback_tenant_idx" on "better_supabase"."knowledge_feedback" ("tenant_id");
create index "knowledge_feedback_user_idx" on "better_supabase"."knowledge_feedback" ("user_id");
alter table "better_supabase"."knowledge_feedback" enable row level security;
revoke all on "better_supabase"."knowledge_feedback" from public, anon, authenticated;
grant select, insert, update on "better_supabase"."knowledge_feedback" to authenticated;
grant all on "better_supabase"."knowledge_feedback" to service_role;
create policy bsb_knowledge_feedback_read on "better_supabase"."knowledge_feedback"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"));
create policy bsb_knowledge_feedback_insert on "better_supabase"."knowledge_feedback"
  for insert to authenticated
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));
create policy bsb_knowledge_feedback_update on "better_supabase"."knowledge_feedback"
  for update to authenticated
  using (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid())) and (select better_supabase.actor_may_write()))
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));

-- The signals the client scores a document on: its status and chunks, when it
-- was last reviewed and is next due, and the votes with their reasons. Runs as
-- the caller, so a document the caller cannot read is not found.
create or replace function "better_supabase"."knowledge_document_quality"(document_id uuid, default_days integer default 180)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select jsonb_build_object(
    'documentId', x."id",
    'title', x."title",
    'status', x."status",
    'chunkCount', x."chunk_count",
    'updatedAt', x."updated_at",
    'reviewedAt', rv."reviewed_at",
    'reviewEveryDays', coalesce(rv."review_every_days", knowledge_document_quality.default_days),
    'dueAt', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)),
    'stale', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)) < now(),
    'helpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and v."helpful"),
    'notHelpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and not v."helpful"),
    'reasons', coalesce((
      select jsonb_object_agg(g.reason, g.n)
      from (
        select v."reason" as reason, count(*) as n
        from "better_supabase"."knowledge_feedback" v
        where v."document_id" = x."id" and not v."helpful"
        group by v."reason"
      ) g
    ), '{}'::jsonb)
  )
  into v_result
  from "better_supabase"."knowledge_documents" x
  left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
  where x."id" = knowledge_document_quality.document_id;

  if v_result is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  return v_result;
end;
$$;
revoke execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) to authenticated, service_role;

-- The caller's documents of a tenant that are past their review date, oldest
-- first. A document without its own interval uses default_days.
create or replace function "better_supabase"."stale_knowledge_documents"(tenant uuid, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'documentId', s.id,
    'title', s.title,
    'reviewedAt', s.reviewed_at,
    'dueAt', s.due_at
  ) order by s.due_at, s.id), '[]'::jsonb)
  from (
    select x."id" as id, x."title" as title, rv."reviewed_at" as reviewed_at,
      coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", stale_knowledge_documents.default_days)) as due_at
    from "better_supabase"."knowledge_documents" x
    left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
    where x."tenant_id" = stale_knowledge_documents.tenant
  ) s
  where s.due_at < now();
$$;
revoke execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) to authenticated, service_role;

-- Marks a document reviewed now, and optionally sets how often it should be.
-- The owner, a manager of the tenant or the service role may review.
-- @bsb-human-only
create or replace function "better_supabase"."review_knowledge_document"(document_id uuid, every_days integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc record;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."owner_id" as owner
  into v_doc
  from "better_supabase"."knowledge_documents" x
  where x."id" = review_knowledge_document.document_id;

  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;

  if v_doc.id is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.read'), false))) then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.manage'), false))) then
    raise exception 'not allowed to review this knowledge document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  if review_knowledge_document.every_days is not null and review_knowledge_document.every_days not between 1 and 3650 then
    raise exception 'every_days is between 1 and 3650' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_document_reviews" ("document_id", "tenant_id", "reviewed_at", "reviewed_by", "review_every_days")
  values (v_doc.id, v_doc.tenant, now(), auth.uid(), review_knowledge_document.every_days)
  on conflict ("document_id") do update set
    "reviewed_at" = excluded."reviewed_at",
    "reviewed_by" = excluded."reviewed_by",
    "review_every_days" = coalesce(excluded."review_every_days", "better_supabase"."knowledge_document_reviews"."review_every_days");

  return "better_supabase"."knowledge_document_quality"(v_doc.id);
end;
$$;
revoke execute on function "better_supabase"."review_knowledge_document"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."review_knowledge_document"(uuid, integer) to authenticated, service_role;

-- Records the caller's vote on a document they can read, replacing an earlier
-- one. A not helpful vote needs a reason.
create or replace function "better_supabase"."rate_knowledge_document"(document_id uuid, helpful boolean, reason text default null, comment text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if auth.uid() is null then
    raise exception 'only a signed-in user can rate a document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  select x."tenant_id" into v_tenant
  from "better_supabase"."knowledge_documents" x
  where x."id" = rate_knowledge_document.document_id;

  if not found then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not rate_knowledge_document.helpful and rate_knowledge_document.reason is null then
    raise exception 'a not helpful vote needs a reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  if rate_knowledge_document.reason is not null and rate_knowledge_document.reason not in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other') then
    raise exception 'unknown reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_feedback" ("document_id", "tenant_id", "user_id", "helpful", "reason", "comment")
  values (
    rate_knowledge_document.document_id,
    v_tenant,
    auth.uid(),
    rate_knowledge_document.helpful,
    case when rate_knowledge_document.helpful then null else rate_knowledge_document.reason end,
    rate_knowledge_document.comment
  )
  on conflict ("document_id", "user_id") do update set
    "helpful" = excluded."helpful",
    "reason" = excluded."reason",
    "comment" = excluded."comment",
    "created_at" = now();

  return "better_supabase"."knowledge_document_quality"(rate_knowledge_document.document_id);
end;
$$;
revoke execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) from public, anon;
grant execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("tenant_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_document_reviews" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_document_reviews" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_document_reviews" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_document_reviews" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_feedback" as restrictive
  for insert to public
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_feedback" as restrictive
  for update to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()))
  )
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_collection_readable"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."knowledge_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."knowledge_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What knowledge declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_knowledge"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"knowledge","level":3,"operations":{"read":"knowledge.read","write":"knowledge.write","manage":"knowledge.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_knowledge"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_knowledge"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block-data knowledge
-- @bsb-hash sha256:d9171447297f9e6ed108a4d70cedd38a4799e0559afcbd52a1956c99df13dd84
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block knowledge@11 managed
-- @bsb-hash sha256:9e1f1a4193d552e89cae4f845c8e79a18412633b684887ce3883bdff0cd62b91
-- Documents and chunks for retrieval with an embedding and a tsvector each, scoped to an organization, agent, project, chat, user or record (subject) and grouped into collections with a visibility, a priority and grants, plus system documents shared with every tenant; hybrid search with reciprocal rank fusion, chunks that keep their embedding when unchanged, and an embed job per document when jobs is installed. With ai-files and jobs, queue_knowledge_file ingests a file through a job.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Collections group documents. automatic ones show up in every search of
-- their tenant, restricted ones only for their grants and admins, disabled
-- ones in no search. A collection without a tenant is a system collection.
-- audience says who its documents may be quoted to: a search names the
-- audiences it answers for and reads no other collection.
create table "better_supabase"."knowledge_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_knowledge_collections_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text,
  "visibility" text not null default 'automatic' constraint bsb_knowledge_collections_visibility_check check ("visibility" in ('automatic', 'restricted', 'disabled')),
  "audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check check ("audience" ~ '^[a-z0-9][a-z0-9_-]{0,49}$'),
  "priority" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index knowledge_collections_name_key on "better_supabase"."knowledge_collections" ("tenant_id", "name") nulls not distinct;
create index knowledge_collections_created_by_idx on "better_supabase"."knowledge_collections" ("created_by");
alter table "better_supabase"."knowledge_collections" enable row level security;
revoke all on "better_supabase"."knowledge_collections" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_collections" to authenticated;
grant all on "better_supabase"."knowledge_collections" to service_role;

create table "better_supabase"."knowledge_collection_grants" (
  "collection_id" uuid not null references "better_supabase"."knowledge_collections" ("id") on delete cascade,
  "tenant_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "team_id" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_knowledge_collection_grants_check check (("user_id" is null) <> ("team_id" is null))
);
create unique index knowledge_collection_grants_key on "better_supabase"."knowledge_collection_grants" ("collection_id", "user_id", "team_id") nulls not distinct;
create index knowledge_collection_grants_user_idx on "better_supabase"."knowledge_collection_grants" ("user_id") where "user_id" is not null;
create index knowledge_collection_grants_tenant_idx on "better_supabase"."knowledge_collection_grants" ("tenant_id") where "tenant_id" is not null;
alter table "better_supabase"."knowledge_collection_grants" enable row level security;
revoke all on "better_supabase"."knowledge_collection_grants" from public, anon, authenticated;
grant all on "better_supabase"."knowledge_collection_grants" to service_role;

-- Security definer, so the documents policy can check grants the caller
-- can't select.
create or replace function "better_supabase"."knowledge_collection_readable"(collection_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."knowledge_collections" c
    where c."id" = knowledge_collection_readable.collection_id
      and (c."tenant_id" is null or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.read'), false))
      and (c."visibility" = 'automatic'
        or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (c."tenant_id" is not null and coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.manage'), false)))
        or exists (
          select 1 from "better_supabase"."knowledge_collection_grants" x
          where x."collection_id" = c."id" and (x."user_id" = auth.uid() or (x."team_id" is not null and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id" = x."team_id" and tm."user_id" = auth.uid())))
        ))
  )
$$;
revoke execute on function "better_supabase"."knowledge_collection_readable"(uuid) from public, anon;
grant execute on function "better_supabase"."knowledge_collection_readable"(uuid) to authenticated, service_role;
create policy bsb_knowledge_collections_read on "better_supabase"."knowledge_collections"
  for select to authenticated
  using ("better_supabase"."knowledge_collection_readable"("id"));

-- Creates a collection. A tenant's admins create its collections; only the
-- service role creates a system collection (tenant null).

create or replace function "better_supabase"."create_knowledge_collection"(
  tenant uuid,
  name text,
  description text default null,
  visibility text default 'automatic',
  priority integer default 0,
  audience text default 'internal'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_knowledge_collection.tenant is not null and coalesce(better_supabase.can('tenant', create_knowledge_collection.tenant, 'knowledge.manage'), false))) then
    raise exception 'only admins add knowledge collections' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_collection.visibility is null or create_knowledge_collection.visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', create_knowledge_collection.visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  if create_knowledge_collection.audience is null or create_knowledge_collection.audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', create_knowledge_collection.audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  insert into "better_supabase"."knowledge_collections" ("tenant_id", "name", "description", "visibility", "audience", "priority", "created_by")
  values (create_knowledge_collection.tenant, create_knowledge_collection.name, create_knowledge_collection.description, create_knowledge_collection.visibility, create_knowledge_collection.audience, coalesce(create_knowledge_collection.priority, 0), auth.uid())
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) to authenticated, service_role;

-- Changes the name, description, visibility, audience or priority a patch names.
create or replace function "better_supabase"."update_knowledge_collection"(collection_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_visibility text := coalesce(update_knowledge_collection.patch ->> 'visibility', 'automatic');
  v_audience text := update_knowledge_collection.patch ->> 'audience';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = update_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', update_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if update_knowledge_collection.patch ? 'visibility' then
  if v_visibility is null or v_visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', v_visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  end if;
  if update_knowledge_collection.patch ? 'audience' then
  if v_audience is null or v_audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', v_audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  end if;
  update "better_supabase"."knowledge_collections" x set
    "name" = coalesce(update_knowledge_collection.patch ->> 'name', x."name"),
    "description" = case when update_knowledge_collection.patch ? 'description' then update_knowledge_collection.patch ->> 'description' else x."description" end,
    "visibility" = case when update_knowledge_collection.patch ? 'visibility' then v_visibility else x."visibility" end,
    "audience" = case when update_knowledge_collection.patch ? 'audience' then v_audience else x."audience" end,
    "priority" = coalesce((update_knowledge_collection.patch ->> 'priority')::integer, x."priority"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) to authenticated, service_role;

-- Deletes a collection; its documents stay, without a collection.
create or replace function "better_supabase"."delete_knowledge_collection"(collection_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = delete_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', delete_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  delete from "better_supabase"."knowledge_collections" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_collection"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant, system ones included,
-- highest priority first.
create or replace function "better_supabase"."list_knowledge_collections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."priority" desc, x."name"), '[]')
  from "better_supabase"."knowledge_collections" x
  where x."tenant_id" = list_knowledge_collections.tenant or x."tenant_id" is null
$$;
revoke execute on function "better_supabase"."list_knowledge_collections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collections"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant as a keyset page (ADR 1077),
-- system ones included, highest priority first. filters is { visibility (a
-- value or a list), search (name, description), sort (priority, name,
-- createdAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. audience filters like visibility.
create or replace function "better_supabase"."page_knowledge_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_collections.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility', 'audience') then
      raise exception 'facet is one of visibility, audience' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text when 'audience' then (x."audience")::text end) as v
      from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('priority', 'name', 'createdAt') then
    raise exception 'sort is one of priority, name, createdAt' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller can read, or null.
create or replace function "better_supabase"."get_knowledge_collection"(collection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_collections" x where x."id" = get_knowledge_collection.collection_id
$$;
revoke execute on function "better_supabase"."get_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_collection"(uuid) to authenticated, service_role;

-- Grants a user or a team a restricted collection, or revokes it. Returns
-- whether anything changed. The grant keeps the collection's tenant.

create or replace function "better_supabase"."set_knowledge_collection_grant"(collection_id uuid, user_id uuid default null, team_id uuid default null, granted boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = set_knowledge_collection_grant.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', set_knowledge_collection_grant.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if (set_knowledge_collection_grant.user_id is null) = (set_knowledge_collection_grant.team_id is null) then
    raise exception 'name a user or a team' using errcode = '22023', hint = 'KNOWLEDGE_GRANT';
  end if;
  if set_knowledge_collection_grant.granted then
    insert into "better_supabase"."knowledge_collection_grants" ("collection_id", "tenant_id", "user_id", "team_id")
    values (v_row."id", v_row."tenant_id", set_knowledge_collection_grant.user_id, set_knowledge_collection_grant.team_id)
    on conflict do nothing;
  else
    delete from "better_supabase"."knowledge_collection_grants" x
    where x."collection_id" = v_row."id"
      and x."user_id" is not distinct from set_knowledge_collection_grant.user_id
      and x."team_id" is not distinct from set_knowledge_collection_grant.team_id;
  end if;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, uuid, boolean) to authenticated, service_role;

-- The grants of a collection, for its admins.
create or replace function "better_supabase"."list_knowledge_collection_grants"(collection_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = list_knowledge_collection_grants.collection_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', list_knowledge_collection_grants.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('user_id', x."user_id", 'team_id', x."team_id", 'created_at', x."created_at") order by x."created_at"), '[]')
    from "better_supabase"."knowledge_collection_grants" x where x."collection_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) to authenticated, service_role;

-- Documents for retrieval: uploaded files, pasted text and synced rows, split
-- into chunks with an embedding and a tsvector each. The app chunks and
-- embeds; the database stores, scopes and searches.
create table "better_supabase"."knowledge_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "owner_id" uuid references auth.users (id) on delete cascade,
  "scope" text not null default 'user' constraint bsb_knowledge_documents_scope_check check ("scope" in ('organization', 'agent', 'project', 'chat', 'user', 'subject')),
  "scope_id" uuid,
  "file_id" uuid references "better_supabase"."ai_files" ("id") on delete cascade,
  "title" text not null constraint bsb_knowledge_documents_title_check check (length("title") >= 1 and length("title") <= 500),
  "source" text,
  "metadata" jsonb not null default '{}' constraint bsb_knowledge_documents_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "status" text not null default 'pending' constraint bsb_knowledge_documents_status_check check ("status" in ('pending', 'ready', 'failed')),
  "error" text,
  "chunk_count" integer not null default 0,
  "embedding_model" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_knowledge_documents_check check (("scope" in ('organization', 'subject')) = ("scope_id" is null)),
  constraint bsb_knowledge_documents_system_check check ("tenant_id" is not null or ("scope" = 'organization' and "owner_id" is null))
);
alter table "better_supabase"."knowledge_documents" add column "collection_id" uuid references "better_supabase"."knowledge_collections" ("id") on delete set null;
alter table "better_supabase"."knowledge_documents" add column "subject_type" text constraint bsb_knowledge_documents_subject_type_check check (length("subject_type") >= 1 and length("subject_type") <= 100);
alter table "better_supabase"."knowledge_documents" add column "subject_id" text constraint bsb_knowledge_documents_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200);
alter table "better_supabase"."knowledge_documents" add constraint bsb_knowledge_documents_subject_check check (("scope" = 'subject') = ("subject_type" is not null and "subject_id" is not null));
create index knowledge_documents_subject_idx on "better_supabase"."knowledge_documents" ("subject_type", "subject_id") where "subject_type" is not null;
create index knowledge_documents_tenant_idx on "better_supabase"."knowledge_documents" ("tenant_id", "scope", "scope_id");
create index knowledge_documents_owner_idx on "better_supabase"."knowledge_documents" ("owner_id") where "owner_id" is not null;
create index knowledge_documents_collection_idx on "better_supabase"."knowledge_documents" ("collection_id") where "collection_id" is not null;
create index knowledge_documents_file_idx on "better_supabase"."knowledge_documents" ("file_id") where "file_id" is not null;
create index knowledge_documents_pending_idx on "better_supabase"."knowledge_documents" ("updated_at") where "status" = 'pending';
alter table "better_supabase"."knowledge_documents" enable row level security;
revoke all on "better_supabase"."knowledge_documents" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_documents" to authenticated;
grant all on "better_supabase"."knowledge_documents" to service_role;
create policy bsb_knowledge_documents_read on "better_supabase"."knowledge_documents"
  for select to authenticated
  using (("tenant_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and ("scope_id" is not null and "better_supabase"."ai_chat_can_read"("scope_id")))) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")));

-- A chunk is visible when its document is, so search inherits the scopes.
-- context is a prefix that places the chunk in its document (a title, a
-- heading path, a sentence a model wrote): the embedding and the full-text
-- index cover it with the content, and a hit returns it apart. language is the
-- text search configuration of the chunk, one of options.languages.
create table "better_supabase"."knowledge_chunks" (
  "document_id" uuid not null references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "idx" integer not null constraint bsb_knowledge_chunks_idx_check check ("idx" >= 0),
  "content" text not null constraint bsb_knowledge_chunks_content_check check (length("content") > 0),
  "context" text constraint bsb_knowledge_chunks_context_check check (length("context") <= 4000),
  "language" text not null default 'simple' constraint bsb_knowledge_chunks_language_check check ("language" in ('simple')),
  "token_count" integer,
  "embedding" extensions.vector(1536),
  "embedding_model" text,
  "embedding_hash" text,
  "metadata" jsonb not null default '{}',
  "tsv" tsvector generated always as (to_tsvector('simple'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end)) stored,
  primary key ("document_id", "idx")
);
create index knowledge_chunks_embedding_idx on "better_supabase"."knowledge_chunks" using hnsw ("embedding" extensions.vector_cosine_ops);
create index knowledge_chunks_tsv_idx on "better_supabase"."knowledge_chunks" using gin ("tsv");
create index knowledge_chunks_pending_idx on "better_supabase"."knowledge_chunks" ("document_id", "idx") where "embedding" is null;
alter table "better_supabase"."knowledge_chunks" enable row level security;
revoke all on "better_supabase"."knowledge_chunks" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_chunks" to authenticated;
grant all on "better_supabase"."knowledge_chunks" to service_role;
create policy bsb_knowledge_chunks_read on "better_supabase"."knowledge_chunks"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "document_id"));

-- Creates a document for the caller (or for owner, as the service role).
-- Organization and agent knowledge needs the manage permission. Only the
-- service role creates a system document (tenant null, organization scope).
-- A document joins a collection of its tenant, or a system collection.
-- Subject knowledge names a record (subject_type, subject_id) of the tenant
-- that the caller can read, and is read only by those who can read it.

create or replace function "better_supabase"."create_knowledge_document"(
  tenant uuid,
  title text,
  scope text default 'user',
  scope_id uuid default null,
  file_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then create_knowledge_document.owner else auth.uid() end;
  v_scope_id uuid := create_knowledge_document.scope_id;
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and (auth.uid() is null or create_knowledge_document.tenant is null or not coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.write'), false)) then
    raise exception 'you may not add knowledge here' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.tenant is null then
    v_owner := null;
  end if;
  if create_knowledge_document.collection_id is not null and not exists (
    select 1 from "better_supabase"."knowledge_collections" kc
    where kc."id" = create_knowledge_document.collection_id
      and (kc."tenant_id" is null or kc."tenant_id" = create_knowledge_document.tenant)
      and "better_supabase"."knowledge_collection_readable"(kc."id")
  ) then
    raise exception 'collection % not found', create_knowledge_document.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if create_knowledge_document.scope in ('organization', 'agent') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.manage'), false)) then
    raise exception 'only admins add % knowledge', create_knowledge_document.scope using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.scope = 'user' then
    v_scope_id := coalesce(v_scope_id, v_owner);
    if v_scope_id is null or v_scope_id is distinct from v_owner then
      raise exception 'user knowledge belongs to its owner' using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
    end if;
  end if;
  if create_knowledge_document.scope is null
    or create_knowledge_document.scope not in ('organization', 'agent', 'project', 'chat', 'user')
    or (create_knowledge_document.scope in ('organization', 'subject')) <> (v_scope_id is null) then
    raise exception '% knowledge needs %', create_knowledge_document.scope, case when create_knowledge_document.scope in ('organization', 'subject') then 'no scope_id' else 'a scope_id' end using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
  end if;
  if (create_knowledge_document.scope = 'subject') <> (create_knowledge_document.subject_type is not null and create_knowledge_document.subject_id is not null)
    or (create_knowledge_document.scope <> 'subject' and (create_knowledge_document.subject_type is not null or create_knowledge_document.subject_id is not null)) then
    raise exception 'subject knowledge needs subject_type and subject_id, and other scopes neither' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if create_knowledge_document.scope = 'chat' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_scope_id is not null and "better_supabase"."ai_chat_can_read"(v_scope_id))) then
    raise exception 'chat % not found', v_scope_id using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if file_id is not null and not exists (
    select 1 from "better_supabase"."ai_files" x
    where x."id" = create_knowledge_document.file_id
      and x."tenant_id" = create_knowledge_document.tenant
      and x."status" = 'ready'
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or x."owner_id" = auth.uid() or coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.manage'), false))
  ) then
    raise exception 'file % not found', file_id using errcode = 'P0002', hint = 'AI_FILE_NOT_FOUND';
  end if;
  insert into "better_supabase"."knowledge_documents" ("tenant_id", "owner_id", "scope", "scope_id", "file_id", "title", "collection_id", "source", "metadata", "subject_type", "subject_id")
  values (create_knowledge_document.tenant, v_owner, create_knowledge_document.scope, v_scope_id, create_knowledge_document.file_id, create_knowledge_document.title, create_knowledge_document.collection_id, create_knowledge_document.source, coalesce(create_knowledge_document.metadata, '{}'), create_knowledge_document.subject_type, create_knowledge_document.subject_id)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) to authenticated, service_role;

-- Replaces a document's chunks. A chunk whose text is unchanged keeps its
-- embedding unless the model changed; the rest wait for the embed job.
-- chunks is a list of {content, context, language, tokens, metadata}, or
-- {"items": list}. A chunk whose context changed is embedded again, since its
-- vector covers the context.
create or replace function "better_supabase"."write_knowledge_chunks"(document_id uuid, chunks jsonb, model text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
  v_count integer;
  v_keep boolean;
  v_items jsonb := case when jsonb_typeof(write_knowledge_chunks.chunks) = 'object' then write_knowledge_chunks.chunks -> 'items' else write_knowledge_chunks.chunks end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = write_knowledge_chunks.document_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    raise exception 'document % not found', document_id using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;
  if coalesce(jsonb_typeof(v_items), '') <> 'array' or jsonb_array_length(v_items) > 10000 then
    raise exception 'chunks must be an array of at most 10000 chunks' using errcode = '22023', hint = 'KNOWLEDGE_CHUNKS';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_items) e
    where e.value ->> 'language' is not null and e.value ->> 'language' not in ('simple')
  ) then
    raise exception 'a chunk names a language outside options.languages' using errcode = '22023', hint = 'KNOWLEDGE_LANGUAGE';
  end if;
  v_count := jsonb_array_length(v_items);
  v_keep := write_knowledge_chunks.model is not distinct from v_row."embedding_model" or write_knowledge_chunks.model is null;
  insert into "better_supabase"."knowledge_chunks" as t ("document_id", "idx", "content", "context", "language", "token_count", "metadata")
  select v_row."id", (e.ord - 1)::integer, e.value ->> 'content', nullif(e.value ->> 'context', ''), coalesce(e.value ->> 'language', 'simple'), (e.value ->> 'tokens')::integer, coalesce(e.value -> 'metadata', '{}')
  from jsonb_array_elements(v_items) with ordinality e(value, ord)
  on conflict ("document_id", "idx") do update set
    "content" = excluded."content",
    "context" = excluded."context",
    "language" = excluded."language",
    "token_count" = excluded."token_count",
    "metadata" = excluded."metadata",
    "embedding" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding" end,
    "embedding_model" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_model" end,
    "embedding_hash" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_hash" end;
  delete from "better_supabase"."knowledge_chunks" x where x."document_id" = v_row."id" and x."idx" >= v_count;
  update "better_supabase"."knowledge_documents" x set
    "status" = case when exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is null) then 'pending' else 'ready' end,
    "error" = null,
    "chunk_count" = v_count,
    "embedding_model" = coalesce(write_knowledge_chunks.model, x."embedding_model"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'pending' then
  perform "better_supabase"."enqueue_job"(queue => 'knowledge_embed', payload => jsonb_build_object('document_id', v_row."id"), dedupe_key => 'knowledge:' || v_row."id"::text, dedupe_running => false);
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) to authenticated, service_role;

create or replace function "better_supabase"."get_knowledge_document"(document_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_documents" x where x."id" = get_knowledge_document.document_id
$$;
revoke execute on function "better_supabase"."get_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_document"(uuid) to authenticated, service_role;

-- The documents the caller can read in a tenant, newest first. With a
-- collection, its documents, system ones included. With a record, the
-- subject knowledge about it.

create or replace function "better_supabase"."list_knowledge_documents"(
  tenant uuid,
  scope text default null,
  scope_id uuid default null,
  max_rows integer default 100,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."created_at" desc), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y
    where (y."tenant_id" = list_knowledge_documents.tenant or (y."tenant_id" is null and list_knowledge_documents.collection_id is not null))
      and (list_knowledge_documents.collection_id is null or y."collection_id" = list_knowledge_documents.collection_id)
      and (list_knowledge_documents.scope is null or y."scope" = list_knowledge_documents.scope)
      and (list_knowledge_documents.scope_id is null or y."scope_id" = list_knowledge_documents.scope_id)
      and (list_knowledge_documents.subject_type is null or y."subject_type" = list_knowledge_documents.subject_type)
      and (list_knowledge_documents.subject_id is null or y."subject_id" = list_knowledge_documents.subject_id)
    order by y."created_at" desc
    limit least(greatest(list_knowledge_documents.max_rows, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) to authenticated, service_role;

-- The documents the caller can read in a tenant as a keyset page (ADR 1077).
-- filters is { collectionId (one uuid), scopeId (one uuid), subjectType, subjectId,
-- scope (a value or a list), status (a value or a list), search (title), sort
-- (createdAt, title), direction, facet, count, limit, after, paged,
-- total, totalCap }. With a collection, its documents, system ones included.
create or replace function "better_supabase"."page_knowledge_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_collection text := nullif(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters #>> '{collectionId,0}' else v_filters ->> 'collectionId' end, '');
  v_scope_id text := nullif(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters #>> '{scopeId,0}' else v_filters ->> 'scopeId' end, '');
  v_subject_type text := nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '');
  v_subject_id text := nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '');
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
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters -> 'collectionId' when jsonb_typeof(v_filters -> 'collectionId') in ('string', 'number') then jsonb_build_array(v_filters -> 'collectionId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') or exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters -> 'scopeId' when jsonb_typeof(v_filters -> 'scopeId') in ('string', 'number') then jsonb_build_array(v_filters -> 'scopeId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'collectionId and scopeId are uuids' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('scope', 'status') then
      raise exception 'facet is one of scope, status' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'scope' then (x."scope")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'title') then
    raise exception 'sort is one of createdAt, title' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_knowledge_document"(document_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = delete_knowledge_document.document_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    return false;
  end if;
  delete from "better_supabase"."knowledge_documents" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_document"(uuid) to authenticated, service_role;

-- Hybrid search over the chunks the caller can read: the vector and the
-- full-text rankings fused with reciprocal rank fusion (k = 60), or their
-- scores with text_weight. Up to
-- 10000 searched chunks are all compared. More go through the index, whose
-- iterative scan gives up after hnsw.max_scan_tuples rows of every tenant, so
-- they are compared as well when it finds too few. scopes is a
-- list of {"scope", "id"} objects ({"scope": "subject", "type", "id"} for a
-- record), or {"items": list}; null searches every scope. collections limits it to those collections. System documents count
-- in every tenant, disabled collections in none, and a collection with a
-- higher priority ranks its chunks first, or ranks them by score alone when
-- priority_order is false.
-- audiences names who the answer is for. Only collections with one of those
-- audiences are read, and a document outside any collection counts as
-- 'internal'. The filter holds for every caller, the service role
-- included, and a search that names no audience fails with
-- KNOWLEDGE_AUDIENCE_REQUIRED.
-- The text half matches a chunk that holds any term of the query, in the
-- chunk's own language, and ranks by cover density. With a query embedding a
-- text hit needs at least half of the terms. Stop words of every configured
-- language are dropped from the query first.
-- Returns a JSON array of {document_id, idx, chunk_id, organization_id,
-- collection_id, content, context, language, metadata, title, source, score,
-- similarity}; chunk_id is the document id and idx joined by '#', and organization_id is null for a
-- system document. similarity is the cosine similarity to the query
-- embedding, or null when the chunk has no vector of the query's model; a hit
-- whose similarity is known and below min_similarity is dropped. neighbours
-- adds to each hit the chunks up to that many places before and after it in
-- its document, as {idx, chunk_id, content}, at most 5 each way.
-- text_weight fuses scores instead of ranks when the search has a query
-- embedding: score is the similarity plus text_weight (0 to 1) times the share
-- of the query's terms the chunk holds. Rank fusion lets the best text hit
-- pass a closer vector hit; score fusion keeps the vector order unless the
-- text difference outweighs the similarity difference.
-- The custom plan setting lets the planner fold the null
-- collections parameter, so the collection filter can use its index. A
-- query embedding needs the model that made it: only chunks of documents
-- embedded by that model are compared, since vectors of two models live in
-- different spaces. ef_search sets hnsw.ef_search for this call: a higher value
-- finds more of the true neighbours and takes longer.

create or replace function "better_supabase"."knowledge_search"(
  tenant uuid,
  query_embedding extensions.vector default null,
  query_text text default null,
  scopes jsonb default null,
  k integer default 8,
  filter jsonb default null,
  collections uuid[] default null,
  priority_order boolean default true,
  model text default null,
  ef_search integer default null,
  audiences text[] default null,
  min_similarity double precision default null,
  neighbours integer default 0,
  text_weight double precision default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
set plan_cache_mode = force_custom_plan
as $$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_neighbours integer := least(greatest(coalesce(knowledge_search.neighbours, 0), 0), 5);
  v_text_weight double precision := case when knowledge_search.query_embedding is not null and knowledge_search.text_weight is not null then least(greatest(knowledge_search.text_weight, 0), 1) end;
  v_rows jsonb;
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if coalesce(cardinality(knowledge_search.audiences), 0) = 0 then
    raise exception 'a knowledge search names the audiences it answers for' using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE_REQUIRED';
  end if;
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(knowledge_search.ef_search, 1), 1000)::text, true);
  end if;
  with docs as materialized (
    select x."id" as id, x."tenant_id" as doc_tenant, x."title" as title, x."source" as source, x."collection_id" as collection_id, x."embedding_model" as model, x."chunk_count" as chunks, coalesce((select kc."priority" from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id"), 0) as priority from "better_supabase"."knowledge_documents" x
    where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter)
  ),
  index_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
    from "better_supabase"."knowledge_chunks" t
    where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter) and x."embedding_model" = knowledge_search.model)
      and (select coalesce(sum(docs.chunks), 0) from docs where docs.model = knowledge_search.model) > 10000
    order by t."embedding" operator(extensions.<=>) knowledge_search.query_embedding
    limit v_candidates
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= v_candidates
    union all
    select * from (
      select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
      from "better_supabase"."knowledge_chunks" t
      where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" = any(array(select docs.id from docs where docs.model = knowledge_search.model))
      order by (t."embedding" operator(extensions.<=>) knowledge_search.query_embedding) + 0
      limit v_candidates
    ) e where (select count(*) from index_hits) < v_candidates
  ),
  vector_ranked as (
    select h.document_id, h.idx, h.distance, row_number() over (order by h.distance, h.document_id, h.idx) as rank from vector_hits h
  ),
  terms as materialized (
    select w.term
    from unnest(tsvector_to_array(to_tsvector('simple'::regconfig, coalesce(knowledge_search.query_text, '')))) w(term)
    where w.term !~ '[''\\]'
      and length(to_tsvector('simple'::regconfig, w.term)) > 0
  ),
  queries as materialized (
    select l.language,
      to_tsquery(l.config, string_agg('''' || terms.term || '''', ' | ')) as query,
      array_agg(to_tsquery(l.config, '''' || terms.term || '''')) as term_queries
    from terms cross join (values ('simple', 'simple'::regconfig)) l(language, config)
    group by l.language, l.config
  ),
  text_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, ts_rank_cd(t."tsv", q.query, 1) as text_score,
      held.terms::double precision / cardinality(q.term_queries) as coverage
    from "better_supabase"."knowledge_chunks" t join queries q on q.language = t."language"
    cross join lateral (
      select count(*) as terms from unnest(q.term_queries) term(query) where t."tsv" @@ term.query
    ) held
    where t."tsv" @@ q.query
      and t."document_id" in (select docs.id from docs)
      and (knowledge_search.query_embedding is null or held.terms * 2 >= cardinality(q.term_queries))
    order by text_score desc, document_id, idx
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, x.coverage, row_number() over (order by x.text_score desc, x.document_id, x.idx) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx, v.distance, coalesce(x.coverage, 0) as coverage,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as rank_score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  ),
  scored as (
    select f.document_id, f.idx, f.rank_score, f.coverage, t."document_id"::text || '#' || t."idx"::text as chunk_id, t."content" as content, t."context" as context, t."language" as language,
      t."metadata" as metadata, docs.title, docs.source, docs.collection_id, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority,
      case when knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model and docs.model = knowledge_search.model
        then (1 - coalesce(f.distance, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding))::double precision end as similarity
    from fused f
    join "better_supabase"."knowledge_chunks" t on t."document_id" = f.document_id and t."idx" = f.idx
    join docs on docs.id = f.document_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.chunk_id, 'organization_id', r.doc_tenant, 'collection_id', r.collection_id, 'content', r.content, 'context', r.context, 'language', r.language, 'metadata', r.metadata, 'title', r.title, 'source', r.source, 'score', r.score, 'similarity', r.similarity)
    || case when v_neighbours > 0 then jsonb_build_object('neighbours', (
      select coalesce(jsonb_agg(jsonb_build_object('idx', n."idx", 'chunk_id', n."document_id"::text || '#' || n."idx"::text, 'content', n."content") order by n."idx"), '[]')
      from "better_supabase"."knowledge_chunks" n
      where n."document_id" = r.document_id and n."idx" between r.idx - v_neighbours and r.idx + v_neighbours and n."idx" <> r.idx
    )) else '{}'::jsonb end
    order by r.rank_priority desc, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select s.*, (case when v_text_weight is null then s.rank_score else coalesce(s.similarity, 0) + v_text_weight * s.coverage end)::double precision as score
    from scored s
    where s.similarity is null or s.similarity >= coalesce(knowledge_search.min_similarity, -1)
    order by s.rank_priority desc, score desc, s.document_id, s.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) from public, anon;
grant execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) to authenticated, service_role;

-- How much of the true result the approximate index finds: takes a random
-- sample of stored chunks as queries, runs the vector part of
-- knowledge_search for each, and compares it with an exact search. recall_bps is the
-- average share of the k nearest chunks it found, worst_bps the lowest. A chunk
-- as near as the k-th counts, so duplicates don't lower it. index_used is false
-- for a tenant of up to 10000 chunks, which is searched exactly, and when
-- Postgres chose an exact plan by itself.
-- The exact half reads every chunk of the tenant, so run it off peak.
create or replace function "better_supabase"."probe_knowledge_recall"(tenant uuid default null, sample integer default 50, k integer default 8, ef_search integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    raise exception 'sample must be from 1 to 1000' using errcode = '22023', hint = 'KNOWLEDGE_INVALID';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(probe_knowledge_recall.ef_search, 1), 1000)::text, true);
  end if;
  for v_row in
    select t."document_id" as document_id, t."idx" as idx, t."embedding" as embedding, x."embedding_model" as model
    from "better_supabase"."knowledge_chunks" t join "better_supabase"."knowledge_documents" x on x."id" = t."document_id"
    where t."embedding" is not null and x."embedding_model" is not null and t."embedding_model" = x."embedding_model"
      and (x."tenant_id" = probe_knowledge_recall.tenant or x."tenant_id" is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      execute 'select ' || $query$(select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000$query$
        into v_index_used using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := v_index_used and position('embedding_idx' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with vector_hits as (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit $6
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$$;
revoke execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) to service_role;

-- The chunks of a document still waiting for an embedding, for the worker,
-- with the md5 of each content it passes back to set_knowledge_embeddings.
-- content is what the worker embeds: the chunk's context, a blank line and
-- its content, or the content alone.
create or replace function "better_supabase"."pending_knowledge_chunks"(document_id uuid, batch integer default 64)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('idx', x."idx", 'content', case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end, 'hash', md5(case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end)) order by x."idx"), '[]')
  from (
    select * from "better_supabase"."knowledge_chunks" y
    where y."document_id" = pending_knowledge_chunks.document_id and y."embedding" is null
    order by y."idx"
    limit least(greatest(pending_knowledge_chunks.batch, 1), 2048)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) to service_role;

-- Stores embeddings ([{"idx", "hash", "embedding"}], or {"items": list}) and marks the
-- document ready once no chunk is missing one. Returns how many chunks still wait.
-- hash is the md5 of the content that was embedded: a chunk rewritten since
-- then keeps waiting instead of taking a vector of its old text. Every
-- embedding is pinned to a model: the call names it unless the document
-- already has one, and a document keeps one model, so another model is
-- refused while chunks still hold vectors of the first (reembed clears them).
create or replace function "better_supabase"."set_knowledge_embeddings"(document_id uuid, embeddings jsonb, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer;
  v_model text;
  v_effective_model text;
  v_items jsonb := case when jsonb_typeof(set_knowledge_embeddings.embeddings) = 'object' then set_knowledge_embeddings.embeddings -> 'items' else set_knowledge_embeddings.embeddings end;
begin
  select x."embedding_model" into v_model from "better_supabase"."knowledge_documents" x where x."id" = set_knowledge_embeddings.document_id for update;
  v_effective_model := coalesce(set_knowledge_embeddings.model, v_model);
  if v_effective_model is null then
    raise exception 'embeddings need the model that made them' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  if set_knowledge_embeddings.model is not null and v_model is not null
    and set_knowledge_embeddings.model is distinct from v_model then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, v_model, set_knowledge_embeddings.model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  if exists (select 1 from "better_supabase"."knowledge_chunks" t where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is not null and t."embedding_model" is distinct from v_effective_model) then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, coalesce(v_model, 'another model'), v_effective_model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  update "better_supabase"."knowledge_chunks" t set
    "embedding" = (e.value ->> 'embedding')::extensions.vector(1536),
    "embedding_model" = v_effective_model,
    "embedding_hash" = e.value ->> 'hash'
  from jsonb_array_elements(coalesce(v_items, '[]')) e
  where t."document_id" = set_knowledge_embeddings.document_id and t."idx" = (e.value ->> 'idx')::integer
    and md5(case when t."context" is null then t."content" else t."context" || E'\n\n' || t."content" end) = e.value ->> 'hash';
  select count(*)::integer into v_remaining from "better_supabase"."knowledge_chunks" t
  where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is null;
  update "better_supabase"."knowledge_documents" x set
    "status" = case when v_remaining = 0 then 'ready' else x."status" end,
    "embedding_model" = v_effective_model,
    "updated_at" = now()
  where x."id" = set_knowledge_embeddings.document_id;
  return v_remaining;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) to service_role;

create or replace function "better_supabase"."fail_knowledge_document"(document_id uuid, error text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  update "better_supabase"."knowledge_documents" x set "status" = 'failed', "error" = left(fail_knowledge_document.error, 2000), "updated_at" = now()
  where x."id" = fail_knowledge_document.document_id
  returning true
$$;
revoke execute on function "better_supabase"."fail_knowledge_document"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_knowledge_document"(uuid, text) to service_role;

-- Documents waiting for embeddings, oldest first, for a drain without jobs.
create or replace function "better_supabase"."pending_knowledge_documents"(batch integer default 10)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x."id" order by x."updated_at"), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y where y."status" = 'pending'
    order by y."updated_at"
    limit least(greatest(pending_knowledge_documents.batch, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_documents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_documents"(integer) to service_role;

-- Creates a pending document for a ready ai-files file and enqueues its
-- ingestion on options.ingestQueue: the job reads the file, extracts its
-- text and writes the chunks, which enqueues their embedding.
create or replace function "better_supabase"."queue_knowledge_file"(
  tenant uuid,
  file_id uuid,
  title text default null,
  scope text default 'user',
  scope_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_document jsonb;
begin
  select x."filename" into v_name from "better_supabase"."ai_files" x
  where x."id" = queue_knowledge_file.file_id and x."tenant_id" = queue_knowledge_file.tenant;
  if not found then
    raise exception 'file % not found', queue_knowledge_file.file_id using errcode = 'P0002', hint = 'AI_FILE_NOT_FOUND';
  end if;
  v_document := "better_supabase"."create_knowledge_document"(queue_knowledge_file.tenant, coalesce(queue_knowledge_file.title, v_name), queue_knowledge_file.scope, queue_knowledge_file.scope_id, queue_knowledge_file.file_id, coalesce(queue_knowledge_file.source, v_name), queue_knowledge_file.metadata, queue_knowledge_file.owner);
  perform "better_supabase"."enqueue_job"(queue => 'knowledge_ingest', payload => jsonb_build_object('document_id', v_document ->> 'id'), dedupe_key => 'knowledge-ingest:' || (v_document ->> 'id'), dedupe_running => false);
  return v_document;
end;
$$;
revoke execute on function "better_supabase"."queue_knowledge_file"(uuid, uuid, text, text, uuid, text, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."queue_knowledge_file"(uuid, uuid, text, text, uuid, text, jsonb, uuid) to authenticated, service_role;

-- Clears the embeddings of a tenant's documents (all tenants when null)
-- that another model embedded, so the worker embeds them again.
create or replace function "better_supabase"."reembed_knowledge"(tenant uuid default null, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    update "better_supabase"."knowledge_documents" x set "status" = 'pending', "embedding_model" = reembed_knowledge.model, "updated_at" = now()
    where (reembed_knowledge.tenant is null or x."tenant_id" = reembed_knowledge.tenant)
      and (reembed_knowledge.model is null or x."embedding_model" is distinct from reembed_knowledge.model or exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is not null and p."embedding_model" is distinct from reembed_knowledge.model))
      and x."chunk_count" > 0
    returning x."id"
  loop
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null where t."document_id" = v_id;
  perform "better_supabase"."enqueue_job"(queue => 'knowledge_embed', payload => jsonb_build_object('document_id', v_id), dedupe_key => 'knowledge:' || v_id::text, dedupe_running => false);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reembed_knowledge"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reembed_knowledge"(uuid, text) to service_role;

-- Counts distinct documents with at least one stored vector, grouped by
-- embedding model.
create or replace function "better_supabase"."count_knowledge_embedded_by_model"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object('model', m.model, 'documents', m.documents) order by m.model nulls last),
    '[]'::jsonb
  )
  from (
    select coalesce(t."embedding_model", x."embedding_model") as model,
      count(distinct x."id")::integer as documents
    from "better_supabase"."knowledge_documents" x
    join "better_supabase"."knowledge_chunks" t on t."document_id" = x."id"
    where t."embedding" is not null
      and (count_knowledge_embedded_by_model.tenant is null or x."tenant_id" = count_knowledge_embedded_by_model.tenant)
    group by 1
  ) m
$$;
revoke execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) to service_role;

-- Clears stored vectors matching source_model (or not matching target_model
-- when source_model is null) in one transaction and returns { documents, chunks }.
-- Retries are no-ops because only chunks with stored vectors are updated.
create or replace function "better_supabase"."invalidate_knowledge_embeddings"(
  tenant uuid default null,
  source_model text default null,
  target_model text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_ids uuid[];
  v_id uuid;
  v_documents integer := 0;
  v_chunks integer := 0;
begin
  with cleared as (
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null
    from "better_supabase"."knowledge_documents" x
    where t."document_id" = x."id"
      and t."embedding" is not null
      and (invalidate_knowledge_embeddings.tenant is null or x."tenant_id" = invalidate_knowledge_embeddings.tenant)
      and (
        (invalidate_knowledge_embeddings.source_model is not null and coalesce(t."embedding_model", x."embedding_model") = invalidate_knowledge_embeddings.source_model)
        or (invalidate_knowledge_embeddings.source_model is null and (invalidate_knowledge_embeddings.target_model is null or coalesce(t."embedding_model", x."embedding_model") is distinct from invalidate_knowledge_embeddings.target_model))
      )
    returning t."document_id" as document_id
  ),
  affected as (
    select distinct document_id from cleared
  ),
  updated as (
    update "better_supabase"."knowledge_documents" x set
      "status" = 'pending',
      "embedding_model" = invalidate_knowledge_embeddings.target_model,
      "updated_at" = now()
    from affected a
    where x."id" = a.document_id
    returning x."id" as id
  )
  select array(select id from updated), (select count(*)::integer from cleared)
  into v_ids, v_chunks;
  v_documents := coalesce(cardinality(v_ids), 0);
  foreach v_id in array coalesce(v_ids, array[]::uuid[]) loop
  perform "better_supabase"."enqueue_job"(queue => 'knowledge_embed', payload => jsonb_build_object('document_id', v_id), dedupe_key => 'knowledge:' || v_id::text, dedupe_running => false);
  end loop;
  return jsonb_build_object('documents', v_documents, 'chunks', v_chunks);
end;
$$;
revoke execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) to service_role;
-- When a document was last reviewed, by whom, and how often it should be.
create table "better_supabase"."knowledge_document_reviews" (
  "document_id" uuid primary key references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "tenant_id" uuid,
  "reviewed_at" timestamptz,
  "reviewed_by" uuid references auth.users (id) on delete set null,
  "review_every_days" integer constraint bsb_knowledge_document_reviews_review_every_days_check check ("review_every_days" >= 1 and "review_every_days" <= 3650),
  "created_at" timestamptz not null default now()
);
create index "knowledge_document_reviews_tenant_idx" on "better_supabase"."knowledge_document_reviews" ("tenant_id");
create index "knowledge_document_reviews_reviewed_by_idx" on "better_supabase"."knowledge_document_reviews" ("reviewed_by") where "reviewed_by" is not null;
alter table "better_supabase"."knowledge_document_reviews" enable row level security;
revoke all on "better_supabase"."knowledge_document_reviews" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_document_reviews" to authenticated;
grant all on "better_supabase"."knowledge_document_reviews" to service_role;
create policy bsb_knowledge_document_reviews_read on "better_supabase"."knowledge_document_reviews"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"));

-- One vote per reader and document. A not helpful vote names a reason.
create table "better_supabase"."knowledge_feedback" (
  "document_id" uuid not null references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "tenant_id" uuid,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "helpful" boolean not null,
  "reason" text constraint bsb_knowledge_feedback_reason_check check ("reason" in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other')),
  "comment" text constraint bsb_knowledge_feedback_comment_check check (length("comment") <= 2000),
  "created_at" timestamptz not null default now(),
  primary key ("document_id", "user_id"),
  constraint bsb_knowledge_feedback_vote_check check ("helpful" or "reason" is not null)
);
create index "knowledge_feedback_tenant_idx" on "better_supabase"."knowledge_feedback" ("tenant_id");
create index "knowledge_feedback_user_idx" on "better_supabase"."knowledge_feedback" ("user_id");
alter table "better_supabase"."knowledge_feedback" enable row level security;
revoke all on "better_supabase"."knowledge_feedback" from public, anon, authenticated;
grant select, insert, update on "better_supabase"."knowledge_feedback" to authenticated;
grant all on "better_supabase"."knowledge_feedback" to service_role;
create policy bsb_knowledge_feedback_read on "better_supabase"."knowledge_feedback"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"));
create policy bsb_knowledge_feedback_insert on "better_supabase"."knowledge_feedback"
  for insert to authenticated
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));
create policy bsb_knowledge_feedback_update on "better_supabase"."knowledge_feedback"
  for update to authenticated
  using (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid())) and (select better_supabase.actor_may_write()))
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));

-- The signals the client scores a document on: its status and chunks, when it
-- was last reviewed and is next due, and the votes with their reasons. Runs as
-- the caller, so a document the caller cannot read is not found.
create or replace function "better_supabase"."knowledge_document_quality"(document_id uuid, default_days integer default 180)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select jsonb_build_object(
    'documentId', x."id",
    'title', x."title",
    'status', x."status",
    'chunkCount', x."chunk_count",
    'updatedAt', x."updated_at",
    'reviewedAt', rv."reviewed_at",
    'reviewEveryDays', coalesce(rv."review_every_days", knowledge_document_quality.default_days),
    'dueAt', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)),
    'stale', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)) < now(),
    'helpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and v."helpful"),
    'notHelpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and not v."helpful"),
    'reasons', coalesce((
      select jsonb_object_agg(g.reason, g.n)
      from (
        select v."reason" as reason, count(*) as n
        from "better_supabase"."knowledge_feedback" v
        where v."document_id" = x."id" and not v."helpful"
        group by v."reason"
      ) g
    ), '{}'::jsonb)
  )
  into v_result
  from "better_supabase"."knowledge_documents" x
  left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
  where x."id" = knowledge_document_quality.document_id;

  if v_result is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  return v_result;
end;
$$;
revoke execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) to authenticated, service_role;

-- The caller's documents of a tenant that are past their review date, oldest
-- first. A document without its own interval uses default_days.
create or replace function "better_supabase"."stale_knowledge_documents"(tenant uuid, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'documentId', s.id,
    'title', s.title,
    'reviewedAt', s.reviewed_at,
    'dueAt', s.due_at
  ) order by s.due_at, s.id), '[]'::jsonb)
  from (
    select x."id" as id, x."title" as title, rv."reviewed_at" as reviewed_at,
      coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", stale_knowledge_documents.default_days)) as due_at
    from "better_supabase"."knowledge_documents" x
    left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
    where x."tenant_id" = stale_knowledge_documents.tenant
  ) s
  where s.due_at < now();
$$;
revoke execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) to authenticated, service_role;

-- Marks a document reviewed now, and optionally sets how often it should be.
-- The owner, a manager of the tenant or the service role may review.
-- @bsb-human-only
create or replace function "better_supabase"."review_knowledge_document"(document_id uuid, every_days integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc record;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."owner_id" as owner
  into v_doc
  from "better_supabase"."knowledge_documents" x
  where x."id" = review_knowledge_document.document_id;

  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;

  if v_doc.id is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.read'), false))) then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.manage'), false))) then
    raise exception 'not allowed to review this knowledge document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  if review_knowledge_document.every_days is not null and review_knowledge_document.every_days not between 1 and 3650 then
    raise exception 'every_days is between 1 and 3650' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_document_reviews" ("document_id", "tenant_id", "reviewed_at", "reviewed_by", "review_every_days")
  values (v_doc.id, v_doc.tenant, now(), auth.uid(), review_knowledge_document.every_days)
  on conflict ("document_id") do update set
    "reviewed_at" = excluded."reviewed_at",
    "reviewed_by" = excluded."reviewed_by",
    "review_every_days" = coalesce(excluded."review_every_days", "better_supabase"."knowledge_document_reviews"."review_every_days");

  return "better_supabase"."knowledge_document_quality"(v_doc.id);
end;
$$;
revoke execute on function "better_supabase"."review_knowledge_document"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."review_knowledge_document"(uuid, integer) to authenticated, service_role;

-- Records the caller's vote on a document they can read, replacing an earlier
-- one. A not helpful vote needs a reason.
create or replace function "better_supabase"."rate_knowledge_document"(document_id uuid, helpful boolean, reason text default null, comment text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if auth.uid() is null then
    raise exception 'only a signed-in user can rate a document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  select x."tenant_id" into v_tenant
  from "better_supabase"."knowledge_documents" x
  where x."id" = rate_knowledge_document.document_id;

  if not found then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not rate_knowledge_document.helpful and rate_knowledge_document.reason is null then
    raise exception 'a not helpful vote needs a reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  if rate_knowledge_document.reason is not null and rate_knowledge_document.reason not in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other') then
    raise exception 'unknown reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_feedback" ("document_id", "tenant_id", "user_id", "helpful", "reason", "comment")
  values (
    rate_knowledge_document.document_id,
    v_tenant,
    auth.uid(),
    rate_knowledge_document.helpful,
    case when rate_knowledge_document.helpful then null else rate_knowledge_document.reason end,
    rate_knowledge_document.comment
  )
  on conflict ("document_id", "user_id") do update set
    "helpful" = excluded."helpful",
    "reason" = excluded."reason",
    "comment" = excluded."comment",
    "created_at" = now();

  return "better_supabase"."knowledge_document_quality"(rate_knowledge_document.document_id);
end;
$$;
revoke execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) from public, anon;
grant execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("tenant_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and ("scope_id" is not null and "better_supabase"."ai_chat_can_read"("scope_id")))) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_document_reviews" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_document_reviews" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_document_reviews" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_document_reviews" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_feedback" as restrictive
  for insert to public
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_feedback" as restrictive
  for update to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()))
  )
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_collection_readable"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."knowledge_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."knowledge_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What knowledge declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_knowledge"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"knowledge","level":3,"operations":{"read":"knowledge.read","write":"knowledge.write","manage":"knowledge.manage"},"tables":[
  {"name":"better_supabase.knowledge_documents","table":"\"better_supabase\".\"knowledge_documents\"","user":"owner_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.knowledge_document_reviews","table":"\"better_supabase\".\"knowledge_document_reviews\"","tenant":"tenant_id"},
  {"name":"better_supabase.knowledge_feedback","table":"\"better_supabase\".\"knowledge_feedback\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.knowledge_collections","table":"\"better_supabase\".\"knowledge_collections\"","tenant":"tenant_id"},
  {"name":"better_supabase.knowledge_collection_grants","table":"\"better_supabase\".\"knowledge_collection_grants\"","user":"user_id","tenant":"tenant_id","restore":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_knowledge"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_knowledge"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.knowledge_documents deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"knowledge_document","event_prefix":"knowledge_document"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block-data knowledge
-- @bsb-hash sha256:d9171447297f9e6ed108a4d70cedd38a4799e0559afcbd52a1956c99df13dd84
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block knowledge@11 managed
-- @bsb-hash sha256:d339e13b06adb6852e6e660b4cf49d004a3eb62ffaf6d3e63545aae437e8eaa0
-- Documents and chunks for retrieval with an embedding and a tsvector each, scoped to an organization, agent, project, chat, user or record (subject) and grouped into collections with a visibility, a priority and grants, plus system documents shared with every tenant; hybrid search with reciprocal rank fusion, chunks that keep their embedding when unchanged, and an embed job per document when jobs is installed. With ai-files and jobs, queue_knowledge_file ingests a file through a job.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Collections group documents. automatic ones show up in every search of
-- their tenant, restricted ones only for their grants and admins, disabled
-- ones in no search. A collection without a tenant is a system collection.
-- audience says who its documents may be quoted to: a search names the
-- audiences it answers for and reads no other collection.
create table "app_private"."knowledge_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_knowledge_collections_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text,
  "visibility" text not null default 'automatic' constraint bsb_knowledge_collections_visibility_check check ("visibility" in ('automatic', 'restricted', 'disabled')),
  "audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check check ("audience" ~ '^[a-z0-9][a-z0-9_-]{0,49}$'),
  "priority" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index knowledge_collections_name_key on "app_private"."knowledge_collections" ("tenant_id", "name") nulls not distinct;
create index knowledge_collections_created_by_idx on "app_private"."knowledge_collections" ("created_by");
alter table "app_private"."knowledge_collections" enable row level security;
revoke all on "app_private"."knowledge_collections" from public, anon, authenticated;
grant select on "app_private"."knowledge_collections" to authenticated;
grant all on "app_private"."knowledge_collections" to service_role;

create table "app_private"."knowledge_collection_grants" (
  "collection_id" uuid not null references "app_private"."knowledge_collections" ("id") on delete cascade,
  "tenant_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "created_at" timestamptz not null default now(),
  constraint bsb_knowledge_collection_grants_check check (("user_id" is null) <> ("team_id" is null))
);
create unique index knowledge_collection_grants_key on "app_private"."knowledge_collection_grants" ("collection_id", "user_id", "team_id") nulls not distinct;
create index knowledge_collection_grants_user_idx on "app_private"."knowledge_collection_grants" ("user_id") where "user_id" is not null;
create index knowledge_collection_grants_tenant_idx on "app_private"."knowledge_collection_grants" ("tenant_id") where "tenant_id" is not null;
alter table "app_private"."knowledge_collection_grants" enable row level security;
revoke all on "app_private"."knowledge_collection_grants" from public, anon, authenticated;
grant all on "app_private"."knowledge_collection_grants" to service_role;

-- Security definer, so the documents policy can check grants the caller
-- can't select.
create or replace function "app_private"."knowledge_collection_readable"(collection_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "app_private"."knowledge_collections" c
    where c."id" = knowledge_collection_readable.collection_id
      and (c."tenant_id" is null or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.read'), false))
      and (c."visibility" = 'automatic'
        or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (c."tenant_id" is not null and coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.manage'), false)))
        or exists (
          select 1 from "app_private"."knowledge_collection_grants" x
          where x."collection_id" = c."id" and (x."user_id" = auth.uid())
        ))
  )
$$;
revoke execute on function "app_private"."knowledge_collection_readable"(uuid) from public, anon;
grant execute on function "app_private"."knowledge_collection_readable"(uuid) to authenticated, service_role;
create policy bsb_knowledge_collections_read on "app_private"."knowledge_collections"
  for select to authenticated
  using ("app_private"."knowledge_collection_readable"("id"));

-- Creates a collection. A tenant's admins create its collections; only the
-- service role creates a system collection (tenant null).

create or replace function "app_private"."create_knowledge_collection"(
  tenant uuid,
  name text,
  description text default null,
  visibility text default 'automatic',
  priority integer default 0,
  audience text default 'internal'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_knowledge_collection.tenant is not null and coalesce(better_supabase.can('tenant', create_knowledge_collection.tenant, 'knowledge.manage'), false))) then
    raise exception 'only admins add knowledge collections' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_collection.visibility is null or create_knowledge_collection.visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', create_knowledge_collection.visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  if create_knowledge_collection.audience is null or create_knowledge_collection.audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', create_knowledge_collection.audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  insert into "app_private"."knowledge_collections" ("tenant_id", "name", "description", "visibility", "audience", "priority", "created_by")
  values (create_knowledge_collection.tenant, create_knowledge_collection.name, create_knowledge_collection.description, create_knowledge_collection.visibility, create_knowledge_collection.audience, coalesce(create_knowledge_collection.priority, 0), auth.uid())
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."create_knowledge_collection"(uuid, text, text, text, integer, text) from public, anon;
grant execute on function "app_private"."create_knowledge_collection"(uuid, text, text, text, integer, text) to authenticated, service_role;

-- Changes the name, description, visibility, audience or priority a patch names.
create or replace function "app_private"."update_knowledge_collection"(collection_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."knowledge_collections"%rowtype;
  v_visibility text := coalesce(update_knowledge_collection.patch ->> 'visibility', 'automatic');
  v_audience text := update_knowledge_collection.patch ->> 'audience';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."knowledge_collections" x where x."id" = update_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', update_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if update_knowledge_collection.patch ? 'visibility' then
  if v_visibility is null or v_visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', v_visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  end if;
  if update_knowledge_collection.patch ? 'audience' then
  if v_audience is null or v_audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', v_audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  end if;
  update "app_private"."knowledge_collections" x set
    "name" = coalesce(update_knowledge_collection.patch ->> 'name', x."name"),
    "description" = case when update_knowledge_collection.patch ? 'description' then update_knowledge_collection.patch ->> 'description' else x."description" end,
    "visibility" = case when update_knowledge_collection.patch ? 'visibility' then v_visibility else x."visibility" end,
    "audience" = case when update_knowledge_collection.patch ? 'audience' then v_audience else x."audience" end,
    "priority" = coalesce((update_knowledge_collection.patch ->> 'priority')::integer, x."priority"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."update_knowledge_collection"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."update_knowledge_collection"(uuid, jsonb) to authenticated, service_role;

-- Deletes a collection; its documents stay, without a collection.
create or replace function "app_private"."delete_knowledge_collection"(collection_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."knowledge_collections" x where x."id" = delete_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', delete_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  delete from "app_private"."knowledge_collections" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "app_private"."delete_knowledge_collection"(uuid) from public, anon;
grant execute on function "app_private"."delete_knowledge_collection"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant, system ones included,
-- highest priority first.
create or replace function "app_private"."list_knowledge_collections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."priority" desc, x."name"), '[]')
  from "app_private"."knowledge_collections" x
  where x."tenant_id" = list_knowledge_collections.tenant or x."tenant_id" is null
$$;
revoke execute on function "app_private"."list_knowledge_collections"(uuid) from public, anon;
grant execute on function "app_private"."list_knowledge_collections"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant as a keyset page (ADR 1077),
-- system ones included, highest priority first. filters is { visibility (a
-- value or a list), search (name, description), sort (priority, name,
-- createdAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. audience filters like visibility.
create or replace function "app_private"."page_knowledge_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_collections.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility', 'audience') then
      raise exception 'facet is one of visibility, audience' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text when 'audience' then (x."audience")::text end) as v
      from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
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
      select 1 from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('priority', 'name', 'createdAt') then
    raise exception 'sort is one of priority, name, createdAt' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "app_private"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_knowledge_collections"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_knowledge_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller can read, or null.
create or replace function "app_private"."get_knowledge_collection"(collection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") from "app_private"."knowledge_collections" x where x."id" = get_knowledge_collection.collection_id
$$;
revoke execute on function "app_private"."get_knowledge_collection"(uuid) from public, anon;
grant execute on function "app_private"."get_knowledge_collection"(uuid) to authenticated, service_role;

-- Grants a user or a team a restricted collection, or revokes it. Returns
-- whether anything changed. The grant keeps the collection's tenant.
create or replace function "app_private"."set_knowledge_collection_grant"(collection_id uuid, user_id uuid default null, team_id text default null, granted boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."knowledge_collections"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."knowledge_collections" x where x."id" = set_knowledge_collection_grant.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', set_knowledge_collection_grant.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if (set_knowledge_collection_grant.user_id is null) = (set_knowledge_collection_grant.team_id is null) then
    raise exception 'name a user or a team' using errcode = '22023', hint = 'KNOWLEDGE_GRANT';
  end if;
  if set_knowledge_collection_grant.granted then
    insert into "app_private"."knowledge_collection_grants" ("collection_id", "tenant_id", "user_id", "team_id")
    values (v_row."id", v_row."tenant_id", set_knowledge_collection_grant.user_id, set_knowledge_collection_grant.team_id)
    on conflict do nothing;
  else
    delete from "app_private"."knowledge_collection_grants" x
    where x."collection_id" = v_row."id"
      and x."user_id" is not distinct from set_knowledge_collection_grant.user_id
      and x."team_id" is not distinct from set_knowledge_collection_grant.team_id;
  end if;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "app_private"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) from public, anon;
grant execute on function "app_private"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) to authenticated, service_role;

-- The grants of a collection, for its admins.
create or replace function "app_private"."list_knowledge_collection_grants"(collection_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."knowledge_collections"%rowtype;
begin
  select * into v_row from "app_private"."knowledge_collections" x where x."id" = list_knowledge_collection_grants.collection_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', list_knowledge_collection_grants.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('user_id', x."user_id", 'team_id', x."team_id", 'created_at', x."created_at") order by x."created_at"), '[]')
    from "app_private"."knowledge_collection_grants" x where x."collection_id" = v_row."id"
  );
end;
$$;
revoke execute on function "app_private"."list_knowledge_collection_grants"(uuid) from public, anon;
grant execute on function "app_private"."list_knowledge_collection_grants"(uuid) to authenticated, service_role;

-- Documents for retrieval: uploaded files, pasted text and synced rows, split
-- into chunks with an embedding and a tsvector each. The app chunks and
-- embeds; the database stores, scopes and searches.
create table "app_private"."knowledge_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "owner_id" uuid references auth.users (id) on delete cascade,
  "scope" text not null default 'user' constraint bsb_knowledge_documents_scope_check check ("scope" in ('organization', 'agent', 'project', 'chat', 'user', 'subject')),
  "scope_id" uuid,
  "file_id" uuid,
  "title" text not null constraint bsb_knowledge_documents_title_check check (length("title") >= 1 and length("title") <= 500),
  "source" text,
  "metadata" jsonb not null default '{}' constraint bsb_knowledge_documents_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "status" text not null default 'pending' constraint bsb_knowledge_documents_status_check check ("status" in ('pending', 'ready', 'failed')),
  "error" text,
  "chunk_count" integer not null default 0,
  "embedding_model" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_knowledge_documents_check check (("scope" in ('organization', 'subject')) = ("scope_id" is null)),
  constraint bsb_knowledge_documents_system_check check ("tenant_id" is not null or ("scope" = 'organization' and "owner_id" is null))
);
alter table "app_private"."knowledge_documents" add column "collection_id" uuid references "app_private"."knowledge_collections" ("id") on delete set null;
alter table "app_private"."knowledge_documents" add column "subject_type" text constraint bsb_knowledge_documents_subject_type_check check (length("subject_type") >= 1 and length("subject_type") <= 100);
alter table "app_private"."knowledge_documents" add column "subject_id" text constraint bsb_knowledge_documents_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200);
alter table "app_private"."knowledge_documents" add constraint bsb_knowledge_documents_subject_check check (("scope" = 'subject') = ("subject_type" is not null and "subject_id" is not null));
create index knowledge_documents_subject_idx on "app_private"."knowledge_documents" ("subject_type", "subject_id") where "subject_type" is not null;
create index knowledge_documents_tenant_idx on "app_private"."knowledge_documents" ("tenant_id", "scope", "scope_id");
create index knowledge_documents_owner_idx on "app_private"."knowledge_documents" ("owner_id") where "owner_id" is not null;
create index knowledge_documents_collection_idx on "app_private"."knowledge_documents" ("collection_id") where "collection_id" is not null;
create index knowledge_documents_file_idx on "app_private"."knowledge_documents" ("file_id") where "file_id" is not null;
create index knowledge_documents_pending_idx on "app_private"."knowledge_documents" ("updated_at") where "status" = 'pending';
alter table "app_private"."knowledge_documents" enable row level security;
revoke all on "app_private"."knowledge_documents" from public, anon, authenticated;
grant select on "app_private"."knowledge_documents" to authenticated;
grant all on "app_private"."knowledge_documents" to service_role;
create policy bsb_knowledge_documents_read on "app_private"."knowledge_documents"
  for select to authenticated
  using (("tenant_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "app_private"."knowledge_collection_readable"("collection_id")));

-- A chunk is visible when its document is, so search inherits the scopes.
-- context is a prefix that places the chunk in its document (a title, a
-- heading path, a sentence a model wrote): the embedding and the full-text
-- index cover it with the content, and a hit returns it apart. language is the
-- text search configuration of the chunk, one of options.languages.
create table "app_private"."knowledge_chunks" (
  "document_id" uuid not null references "app_private"."knowledge_documents" ("id") on delete cascade,
  "idx" integer not null constraint bsb_knowledge_chunks_idx_check check ("idx" >= 0),
  "content" text not null constraint bsb_knowledge_chunks_content_check check (length("content") > 0),
  "context" text constraint bsb_knowledge_chunks_context_check check (length("context") <= 4000),
  "language" text not null default 'simple' constraint bsb_knowledge_chunks_language_check check ("language" in ('simple')),
  "token_count" integer,
  "embedding" extensions.vector(1536),
  "embedding_model" text,
  "embedding_hash" text,
  "metadata" jsonb not null default '{}',
  "tsv" tsvector generated always as (to_tsvector('simple'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end)) stored,
  primary key ("document_id", "idx")
);
create index knowledge_chunks_embedding_idx on "app_private"."knowledge_chunks" using hnsw ("embedding" extensions.vector_cosine_ops);
create index knowledge_chunks_tsv_idx on "app_private"."knowledge_chunks" using gin ("tsv");
create index knowledge_chunks_pending_idx on "app_private"."knowledge_chunks" ("document_id", "idx") where "embedding" is null;
alter table "app_private"."knowledge_chunks" enable row level security;
revoke all on "app_private"."knowledge_chunks" from public, anon, authenticated;
grant select on "app_private"."knowledge_chunks" to authenticated;
grant all on "app_private"."knowledge_chunks" to service_role;
create policy bsb_knowledge_chunks_read on "app_private"."knowledge_chunks"
  for select to authenticated
  using (exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "document_id"));

-- Creates a document for the caller (or for owner, as the service role).
-- Organization and agent knowledge needs the manage permission. Only the
-- service role creates a system document (tenant null, organization scope).
-- A document joins a collection of its tenant, or a system collection.
-- Subject knowledge names a record (subject_type, subject_id) of the tenant
-- that the caller can read, and is read only by those who can read it.

create or replace function "app_private"."create_knowledge_document"(
  tenant uuid,
  title text,
  scope text default 'user',
  scope_id uuid default null,
  file_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then create_knowledge_document.owner else auth.uid() end;
  v_scope_id uuid := create_knowledge_document.scope_id;
  v_row "app_private"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and (auth.uid() is null or create_knowledge_document.tenant is null or not coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.write'), false)) then
    raise exception 'you may not add knowledge here' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.tenant is null then
    v_owner := null;
  end if;
  if create_knowledge_document.collection_id is not null and not exists (
    select 1 from "app_private"."knowledge_collections" kc
    where kc."id" = create_knowledge_document.collection_id
      and (kc."tenant_id" is null or kc."tenant_id" = create_knowledge_document.tenant)
      and "app_private"."knowledge_collection_readable"(kc."id")
  ) then
    raise exception 'collection % not found', create_knowledge_document.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if create_knowledge_document.scope in ('organization', 'agent') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.manage'), false)) then
    raise exception 'only admins add % knowledge', create_knowledge_document.scope using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.scope = 'user' then
    v_scope_id := coalesce(v_scope_id, v_owner);
    if v_scope_id is null or v_scope_id is distinct from v_owner then
      raise exception 'user knowledge belongs to its owner' using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
    end if;
  end if;
  if create_knowledge_document.scope is null
    or create_knowledge_document.scope not in ('organization', 'agent', 'project', 'chat', 'user')
    or (create_knowledge_document.scope in ('organization', 'subject')) <> (v_scope_id is null) then
    raise exception '% knowledge needs %', create_knowledge_document.scope, case when create_knowledge_document.scope in ('organization', 'subject') then 'no scope_id' else 'a scope_id' end using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
  end if;
  if (create_knowledge_document.scope = 'subject') <> (create_knowledge_document.subject_type is not null and create_knowledge_document.subject_id is not null)
    or (create_knowledge_document.scope <> 'subject' and (create_knowledge_document.subject_type is not null or create_knowledge_document.subject_id is not null)) then
    raise exception 'subject knowledge needs subject_type and subject_id, and other scopes neither' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if create_knowledge_document.scope = 'chat' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or false) then
    raise exception 'chat % not found', v_scope_id using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "app_private"."knowledge_documents" ("tenant_id", "owner_id", "scope", "scope_id", "file_id", "title", "collection_id", "source", "metadata", "subject_type", "subject_id")
  values (create_knowledge_document.tenant, v_owner, create_knowledge_document.scope, v_scope_id, create_knowledge_document.file_id, create_knowledge_document.title, create_knowledge_document.collection_id, create_knowledge_document.source, coalesce(create_knowledge_document.metadata, '{}'), create_knowledge_document.subject_type, create_knowledge_document.subject_id)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) from public, anon;
grant execute on function "app_private"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) to authenticated, service_role;

-- Replaces a document's chunks. A chunk whose text is unchanged keeps its
-- embedding unless the model changed; the rest wait for the embed job.
-- chunks is a list of {content, context, language, tokens, metadata}, or
-- {"items": list}. A chunk whose context changed is embedded again, since its
-- vector covers the context.
create or replace function "app_private"."write_knowledge_chunks"(document_id uuid, chunks jsonb, model text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."knowledge_documents"%rowtype;
  v_count integer;
  v_keep boolean;
  v_items jsonb := case when jsonb_typeof(write_knowledge_chunks.chunks) = 'object' then write_knowledge_chunks.chunks -> 'items' else write_knowledge_chunks.chunks end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."knowledge_documents" x where x."id" = write_knowledge_chunks.document_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    raise exception 'document % not found', document_id using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;
  if coalesce(jsonb_typeof(v_items), '') <> 'array' or jsonb_array_length(v_items) > 10000 then
    raise exception 'chunks must be an array of at most 10000 chunks' using errcode = '22023', hint = 'KNOWLEDGE_CHUNKS';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_items) e
    where e.value ->> 'language' is not null and e.value ->> 'language' not in ('simple')
  ) then
    raise exception 'a chunk names a language outside options.languages' using errcode = '22023', hint = 'KNOWLEDGE_LANGUAGE';
  end if;
  v_count := jsonb_array_length(v_items);
  v_keep := write_knowledge_chunks.model is not distinct from v_row."embedding_model" or write_knowledge_chunks.model is null;
  insert into "app_private"."knowledge_chunks" as t ("document_id", "idx", "content", "context", "language", "token_count", "metadata")
  select v_row."id", (e.ord - 1)::integer, e.value ->> 'content', nullif(e.value ->> 'context', ''), coalesce(e.value ->> 'language', 'simple'), (e.value ->> 'tokens')::integer, coalesce(e.value -> 'metadata', '{}')
  from jsonb_array_elements(v_items) with ordinality e(value, ord)
  on conflict ("document_id", "idx") do update set
    "content" = excluded."content",
    "context" = excluded."context",
    "language" = excluded."language",
    "token_count" = excluded."token_count",
    "metadata" = excluded."metadata",
    "embedding" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding" end,
    "embedding_model" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_model" end,
    "embedding_hash" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_hash" end;
  delete from "app_private"."knowledge_chunks" x where x."document_id" = v_row."id" and x."idx" >= v_count;
  update "app_private"."knowledge_documents" x set
    "status" = case when exists (select 1 from "app_private"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is null) then 'pending' else 'ready' end,
    "error" = null,
    "chunk_count" = v_count,
    "embedding_model" = coalesce(write_knowledge_chunks.model, x."embedding_model"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'pending' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."write_knowledge_chunks"(uuid, jsonb, text) from public, anon;
grant execute on function "app_private"."write_knowledge_chunks"(uuid, jsonb, text) to authenticated, service_role;

create or replace function "app_private"."get_knowledge_document"(document_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") from "app_private"."knowledge_documents" x where x."id" = get_knowledge_document.document_id
$$;
revoke execute on function "app_private"."get_knowledge_document"(uuid) from public, anon;
grant execute on function "app_private"."get_knowledge_document"(uuid) to authenticated, service_role;

-- The documents the caller can read in a tenant, newest first. With a
-- collection, its documents, system ones included. With a record, the
-- subject knowledge about it.

create or replace function "app_private"."list_knowledge_documents"(
  tenant uuid,
  scope text default null,
  scope_id uuid default null,
  max_rows integer default 100,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."created_at" desc), '[]')
  from (
    select * from "app_private"."knowledge_documents" y
    where (y."tenant_id" = list_knowledge_documents.tenant or (y."tenant_id" is null and list_knowledge_documents.collection_id is not null))
      and (list_knowledge_documents.collection_id is null or y."collection_id" = list_knowledge_documents.collection_id)
      and (list_knowledge_documents.scope is null or y."scope" = list_knowledge_documents.scope)
      and (list_knowledge_documents.scope_id is null or y."scope_id" = list_knowledge_documents.scope_id)
      and (list_knowledge_documents.subject_type is null or y."subject_type" = list_knowledge_documents.subject_type)
      and (list_knowledge_documents.subject_id is null or y."subject_id" = list_knowledge_documents.subject_id)
    order by y."created_at" desc
    limit least(greatest(list_knowledge_documents.max_rows, 1), 1000)
  ) x
$$;
revoke execute on function "app_private"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) from public, anon;
grant execute on function "app_private"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) to authenticated, service_role;

-- The documents the caller can read in a tenant as a keyset page (ADR 1077).
-- filters is { collectionId (one uuid), scopeId (one uuid), subjectType, subjectId,
-- scope (a value or a list), status (a value or a list), search (title), sort
-- (createdAt, title), direction, facet, count, limit, after, paged,
-- total, totalCap }. With a collection, its documents, system ones included.
create or replace function "app_private"."page_knowledge_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_collection text := nullif(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters #>> '{collectionId,0}' else v_filters ->> 'collectionId' end, '');
  v_scope_id text := nullif(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters #>> '{scopeId,0}' else v_filters ->> 'scopeId' end, '');
  v_subject_type text := nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '');
  v_subject_id text := nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '');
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
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters -> 'collectionId' when jsonb_typeof(v_filters -> 'collectionId') in ('string', 'number') then jsonb_build_array(v_filters -> 'collectionId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') or exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters -> 'scopeId' when jsonb_typeof(v_filters -> 'scopeId') in ('string', 'number') then jsonb_build_array(v_filters -> 'scopeId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'collectionId and scopeId are uuids' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('scope', 'status') then
      raise exception 'facet is one of scope, status' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'scope' then (x."scope")::text when 'status' then (x."status")::text end) as v
      from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'title') then
    raise exception 'sort is one of createdAt, title' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_knowledge_documents"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_knowledge_documents"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."delete_knowledge_document"(document_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."knowledge_documents" x where x."id" = delete_knowledge_document.document_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    return false;
  end if;
  delete from "app_private"."knowledge_documents" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "app_private"."delete_knowledge_document"(uuid) from public, anon;
grant execute on function "app_private"."delete_knowledge_document"(uuid) to authenticated, service_role;

-- Hybrid search over the chunks the caller can read: the vector and the
-- full-text rankings fused with reciprocal rank fusion (k = 60), or their
-- scores with text_weight. Up to
-- 10000 searched chunks are all compared. More go through the index, whose
-- iterative scan gives up after hnsw.max_scan_tuples rows of every tenant, so
-- they are compared as well when it finds too few. scopes is a
-- list of {"scope", "id"} objects ({"scope": "subject", "type", "id"} for a
-- record), or {"items": list}; null searches every scope. collections limits it to those collections. System documents count
-- in every tenant, disabled collections in none, and a collection with a
-- higher priority ranks its chunks first, or ranks them by score alone when
-- priority_order is false.
-- audiences names who the answer is for. Only collections with one of those
-- audiences are read, and a document outside any collection counts as
-- 'internal'. The filter holds for every caller, the service role
-- included, and a search that names no audience fails with
-- KNOWLEDGE_AUDIENCE_REQUIRED.
-- The text half matches a chunk that holds any term of the query, in the
-- chunk's own language, and ranks by cover density. With a query embedding a
-- text hit needs at least half of the terms. Stop words of every configured
-- language are dropped from the query first.
-- Returns a JSON array of {document_id, idx, chunk_id, organization_id,
-- collection_id, content, context, language, metadata, title, source, score,
-- similarity}; chunk_id is the document id and idx joined by '#', and organization_id is null for a
-- system document. similarity is the cosine similarity to the query
-- embedding, or null when the chunk has no vector of the query's model; a hit
-- whose similarity is known and below min_similarity is dropped. neighbours
-- adds to each hit the chunks up to that many places before and after it in
-- its document, as {idx, chunk_id, content}, at most 5 each way.
-- text_weight fuses scores instead of ranks when the search has a query
-- embedding: score is the similarity plus text_weight (0 to 1) times the share
-- of the query's terms the chunk holds. Rank fusion lets the best text hit
-- pass a closer vector hit; score fusion keeps the vector order unless the
-- text difference outweighs the similarity difference.
-- The custom plan setting lets the planner fold the null
-- collections parameter, so the collection filter can use its index. A
-- query embedding needs the model that made it: only chunks of documents
-- embedded by that model are compared, since vectors of two models live in
-- different spaces. ef_search sets hnsw.ef_search for this call: a higher value
-- finds more of the true neighbours and takes longer.

create or replace function "app_private"."knowledge_search"(
  tenant uuid,
  query_embedding extensions.vector default null,
  query_text text default null,
  scopes jsonb default null,
  k integer default 8,
  filter jsonb default null,
  collections uuid[] default null,
  priority_order boolean default true,
  model text default null,
  ef_search integer default null,
  audiences text[] default null,
  min_similarity double precision default null,
  neighbours integer default 0,
  text_weight double precision default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
set plan_cache_mode = force_custom_plan
as $$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_neighbours integer := least(greatest(coalesce(knowledge_search.neighbours, 0), 0), 5);
  v_text_weight double precision := case when knowledge_search.query_embedding is not null and knowledge_search.text_weight is not null then least(greatest(knowledge_search.text_weight, 0), 1) end;
  v_rows jsonb;
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if coalesce(cardinality(knowledge_search.audiences), 0) = 0 then
    raise exception 'a knowledge search names the audiences it answers for' using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE_REQUIRED';
  end if;
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(knowledge_search.ef_search, 1), 1000)::text, true);
  end if;
  with docs as materialized (
    select x."id" as id, x."tenant_id" as doc_tenant, x."title" as title, x."source" as source, x."collection_id" as collection_id, x."embedding_model" as model, x."chunk_count" as chunks, coalesce((select kc."priority" from "app_private"."knowledge_collections" kc where kc."id" = x."collection_id"), 0) as priority from "app_private"."knowledge_documents" x
    where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "app_private"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter)
  ),
  index_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
    from "app_private"."knowledge_chunks" t
    where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" in (select x."id" from "app_private"."knowledge_documents" x where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "app_private"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter) and x."embedding_model" = knowledge_search.model)
      and (select coalesce(sum(docs.chunks), 0) from docs where docs.model = knowledge_search.model) > 10000
    order by t."embedding" operator(extensions.<=>) knowledge_search.query_embedding
    limit v_candidates
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= v_candidates
    union all
    select * from (
      select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
      from "app_private"."knowledge_chunks" t
      where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" = any(array(select docs.id from docs where docs.model = knowledge_search.model))
      order by (t."embedding" operator(extensions.<=>) knowledge_search.query_embedding) + 0
      limit v_candidates
    ) e where (select count(*) from index_hits) < v_candidates
  ),
  vector_ranked as (
    select h.document_id, h.idx, h.distance, row_number() over (order by h.distance, h.document_id, h.idx) as rank from vector_hits h
  ),
  terms as materialized (
    select w.term
    from unnest(tsvector_to_array(to_tsvector('simple'::regconfig, coalesce(knowledge_search.query_text, '')))) w(term)
    where w.term !~ '[''\\]'
      and length(to_tsvector('simple'::regconfig, w.term)) > 0
  ),
  queries as materialized (
    select l.language,
      to_tsquery(l.config, string_agg('''' || terms.term || '''', ' | ')) as query,
      array_agg(to_tsquery(l.config, '''' || terms.term || '''')) as term_queries
    from terms cross join (values ('simple', 'simple'::regconfig)) l(language, config)
    group by l.language, l.config
  ),
  text_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, ts_rank_cd(t."tsv", q.query, 1) as text_score,
      held.terms::double precision / cardinality(q.term_queries) as coverage
    from "app_private"."knowledge_chunks" t join queries q on q.language = t."language"
    cross join lateral (
      select count(*) as terms from unnest(q.term_queries) term(query) where t."tsv" @@ term.query
    ) held
    where t."tsv" @@ q.query
      and t."document_id" in (select docs.id from docs)
      and (knowledge_search.query_embedding is null or held.terms * 2 >= cardinality(q.term_queries))
    order by text_score desc, document_id, idx
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, x.coverage, row_number() over (order by x.text_score desc, x.document_id, x.idx) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx, v.distance, coalesce(x.coverage, 0) as coverage,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as rank_score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  ),
  scored as (
    select f.document_id, f.idx, f.rank_score, f.coverage, t."document_id"::text || '#' || t."idx"::text as chunk_id, t."content" as content, t."context" as context, t."language" as language,
      t."metadata" as metadata, docs.title, docs.source, docs.collection_id, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority,
      case when knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model and docs.model = knowledge_search.model
        then (1 - coalesce(f.distance, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding))::double precision end as similarity
    from fused f
    join "app_private"."knowledge_chunks" t on t."document_id" = f.document_id and t."idx" = f.idx
    join docs on docs.id = f.document_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.chunk_id, 'organization_id', r.doc_tenant, 'collection_id', r.collection_id, 'content', r.content, 'context', r.context, 'language', r.language, 'metadata', r.metadata, 'title', r.title, 'source', r.source, 'score', r.score, 'similarity', r.similarity)
    || case when v_neighbours > 0 then jsonb_build_object('neighbours', (
      select coalesce(jsonb_agg(jsonb_build_object('idx', n."idx", 'chunk_id', n."document_id"::text || '#' || n."idx"::text, 'content', n."content") order by n."idx"), '[]')
      from "app_private"."knowledge_chunks" n
      where n."document_id" = r.document_id and n."idx" between r.idx - v_neighbours and r.idx + v_neighbours and n."idx" <> r.idx
    )) else '{}'::jsonb end
    order by r.rank_priority desc, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select s.*, (case when v_text_weight is null then s.rank_score else coalesce(s.similarity, 0) + v_text_weight * s.coverage end)::double precision as score
    from scored s
    where s.similarity is null or s.similarity >= coalesce(knowledge_search.min_similarity, -1)
    order by s.rank_priority desc, score desc, s.document_id, s.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$$;
revoke execute on function "app_private"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) from public, anon;
grant execute on function "app_private"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) to authenticated, service_role;

-- How much of the true result the approximate index finds: takes a random
-- sample of stored chunks as queries, runs the vector part of
-- knowledge_search for each, and compares it with an exact search. recall_bps is the
-- average share of the k nearest chunks it found, worst_bps the lowest. A chunk
-- as near as the k-th counts, so duplicates don't lower it. index_used is false
-- for a tenant of up to 10000 chunks, which is searched exactly, and when
-- Postgres chose an exact plan by itself.
-- The exact half reads every chunk of the tenant, so run it off peak.
create or replace function "app_private"."probe_knowledge_recall"(tenant uuid default null, sample integer default 50, k integer default 8, ef_search integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    raise exception 'sample must be from 1 to 1000' using errcode = '22023', hint = 'KNOWLEDGE_INVALID';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(probe_knowledge_recall.ef_search, 1), 1000)::text, true);
  end if;
  for v_row in
    select t."document_id" as document_id, t."idx" as idx, t."embedding" as embedding, x."embedding_model" as model
    from "app_private"."knowledge_chunks" t join "app_private"."knowledge_documents" x on x."id" = t."document_id"
    where t."embedding" is not null and x."embedding_model" is not null and t."embedding_model" = x."embedding_model"
      and (x."tenant_id" = probe_knowledge_recall.tenant or x."tenant_id" is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "app_private"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "app_private"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "app_private"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "app_private"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "app_private"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      execute 'select ' || $query$(select coalesce(sum(x."chunk_count"), 0) from "app_private"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000$query$
        into v_index_used using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := v_index_used and position('embedding_idx' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "app_private"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "app_private"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "app_private"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "app_private"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "app_private"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with vector_hits as (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "app_private"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "app_private"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit $6
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$$;
revoke execute on function "app_private"."probe_knowledge_recall"(uuid, integer, integer, integer) from public, anon, authenticated;
grant execute on function "app_private"."probe_knowledge_recall"(uuid, integer, integer, integer) to service_role;

-- The chunks of a document still waiting for an embedding, for the worker,
-- with the md5 of each content it passes back to set_knowledge_embeddings.
-- content is what the worker embeds: the chunk's context, a blank line and
-- its content, or the content alone.
create or replace function "app_private"."pending_knowledge_chunks"(document_id uuid, batch integer default 64)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('idx', x."idx", 'content', case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end, 'hash', md5(case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end)) order by x."idx"), '[]')
  from (
    select * from "app_private"."knowledge_chunks" y
    where y."document_id" = pending_knowledge_chunks.document_id and y."embedding" is null
    order by y."idx"
    limit least(greatest(pending_knowledge_chunks.batch, 1), 2048)
  ) x
$$;
revoke execute on function "app_private"."pending_knowledge_chunks"(uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."pending_knowledge_chunks"(uuid, integer) to service_role;

-- Stores embeddings ([{"idx", "hash", "embedding"}], or {"items": list}) and marks the
-- document ready once no chunk is missing one. Returns how many chunks still wait.
-- hash is the md5 of the content that was embedded: a chunk rewritten since
-- then keeps waiting instead of taking a vector of its old text. Every
-- embedding is pinned to a model: the call names it unless the document
-- already has one, and a document keeps one model, so another model is
-- refused while chunks still hold vectors of the first (reembed clears them).
create or replace function "app_private"."set_knowledge_embeddings"(document_id uuid, embeddings jsonb, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer;
  v_model text;
  v_effective_model text;
  v_items jsonb := case when jsonb_typeof(set_knowledge_embeddings.embeddings) = 'object' then set_knowledge_embeddings.embeddings -> 'items' else set_knowledge_embeddings.embeddings end;
begin
  select x."embedding_model" into v_model from "app_private"."knowledge_documents" x where x."id" = set_knowledge_embeddings.document_id for update;
  v_effective_model := coalesce(set_knowledge_embeddings.model, v_model);
  if v_effective_model is null then
    raise exception 'embeddings need the model that made them' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  if set_knowledge_embeddings.model is not null and v_model is not null
    and set_knowledge_embeddings.model is distinct from v_model then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, v_model, set_knowledge_embeddings.model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  if exists (select 1 from "app_private"."knowledge_chunks" t where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is not null and t."embedding_model" is distinct from v_effective_model) then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, coalesce(v_model, 'another model'), v_effective_model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  update "app_private"."knowledge_chunks" t set
    "embedding" = (e.value ->> 'embedding')::extensions.vector(1536),
    "embedding_model" = v_effective_model,
    "embedding_hash" = e.value ->> 'hash'
  from jsonb_array_elements(coalesce(v_items, '[]')) e
  where t."document_id" = set_knowledge_embeddings.document_id and t."idx" = (e.value ->> 'idx')::integer
    and md5(case when t."context" is null then t."content" else t."context" || E'\n\n' || t."content" end) = e.value ->> 'hash';
  select count(*)::integer into v_remaining from "app_private"."knowledge_chunks" t
  where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is null;
  update "app_private"."knowledge_documents" x set
    "status" = case when v_remaining = 0 then 'ready' else x."status" end,
    "embedding_model" = v_effective_model,
    "updated_at" = now()
  where x."id" = set_knowledge_embeddings.document_id;
  return v_remaining;
end;
$$;
revoke execute on function "app_private"."set_knowledge_embeddings"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "app_private"."set_knowledge_embeddings"(uuid, jsonb, text) to service_role;

create or replace function "app_private"."fail_knowledge_document"(document_id uuid, error text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  update "app_private"."knowledge_documents" x set "status" = 'failed', "error" = left(fail_knowledge_document.error, 2000), "updated_at" = now()
  where x."id" = fail_knowledge_document.document_id
  returning true
$$;
revoke execute on function "app_private"."fail_knowledge_document"(uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."fail_knowledge_document"(uuid, text) to service_role;

-- Documents waiting for embeddings, oldest first, for a drain without jobs.
create or replace function "app_private"."pending_knowledge_documents"(batch integer default 10)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x."id" order by x."updated_at"), '[]')
  from (
    select * from "app_private"."knowledge_documents" y where y."status" = 'pending'
    order by y."updated_at"
    limit least(greatest(pending_knowledge_documents.batch, 1), 1000)
  ) x
$$;
revoke execute on function "app_private"."pending_knowledge_documents"(integer) from public, anon, authenticated;
grant execute on function "app_private"."pending_knowledge_documents"(integer) to service_role;

-- Clears the embeddings of a tenant's documents (all tenants when null)
-- that another model embedded, so the worker embeds them again.
create or replace function "app_private"."reembed_knowledge"(tenant uuid default null, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    update "app_private"."knowledge_documents" x set "status" = 'pending', "embedding_model" = reembed_knowledge.model, "updated_at" = now()
    where (reembed_knowledge.tenant is null or x."tenant_id" = reembed_knowledge.tenant)
      and (reembed_knowledge.model is null or x."embedding_model" is distinct from reembed_knowledge.model or exists (select 1 from "app_private"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is not null and p."embedding_model" is distinct from reembed_knowledge.model))
      and x."chunk_count" > 0
    returning x."id"
  loop
    update "app_private"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null where t."document_id" = v_id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."reembed_knowledge"(uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."reembed_knowledge"(uuid, text) to service_role;

-- Counts distinct documents with at least one stored vector, grouped by
-- embedding model.
create or replace function "app_private"."count_knowledge_embedded_by_model"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object('model', m.model, 'documents', m.documents) order by m.model nulls last),
    '[]'::jsonb
  )
  from (
    select coalesce(t."embedding_model", x."embedding_model") as model,
      count(distinct x."id")::integer as documents
    from "app_private"."knowledge_documents" x
    join "app_private"."knowledge_chunks" t on t."document_id" = x."id"
    where t."embedding" is not null
      and (count_knowledge_embedded_by_model.tenant is null or x."tenant_id" = count_knowledge_embedded_by_model.tenant)
    group by 1
  ) m
$$;
revoke execute on function "app_private"."count_knowledge_embedded_by_model"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."count_knowledge_embedded_by_model"(uuid) to service_role;

-- Clears stored vectors matching source_model (or not matching target_model
-- when source_model is null) in one transaction and returns { documents, chunks }.
-- Retries are no-ops because only chunks with stored vectors are updated.
create or replace function "app_private"."invalidate_knowledge_embeddings"(
  tenant uuid default null,
  source_model text default null,
  target_model text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_ids uuid[];
  v_id uuid;
  v_documents integer := 0;
  v_chunks integer := 0;
begin
  with cleared as (
    update "app_private"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null
    from "app_private"."knowledge_documents" x
    where t."document_id" = x."id"
      and t."embedding" is not null
      and (invalidate_knowledge_embeddings.tenant is null or x."tenant_id" = invalidate_knowledge_embeddings.tenant)
      and (
        (invalidate_knowledge_embeddings.source_model is not null and coalesce(t."embedding_model", x."embedding_model") = invalidate_knowledge_embeddings.source_model)
        or (invalidate_knowledge_embeddings.source_model is null and (invalidate_knowledge_embeddings.target_model is null or coalesce(t."embedding_model", x."embedding_model") is distinct from invalidate_knowledge_embeddings.target_model))
      )
    returning t."document_id" as document_id
  ),
  affected as (
    select distinct document_id from cleared
  ),
  updated as (
    update "app_private"."knowledge_documents" x set
      "status" = 'pending',
      "embedding_model" = invalidate_knowledge_embeddings.target_model,
      "updated_at" = now()
    from affected a
    where x."id" = a.document_id
    returning x."id" as id
  )
  select array(select id from updated), (select count(*)::integer from cleared)
  into v_ids, v_chunks;
  v_documents := coalesce(cardinality(v_ids), 0);
  return jsonb_build_object('documents', v_documents, 'chunks', v_chunks);
end;
$$;
revoke execute on function "app_private"."invalidate_knowledge_embeddings"(uuid, text, text) from public, anon, authenticated;
grant execute on function "app_private"."invalidate_knowledge_embeddings"(uuid, text, text) to service_role;
-- When a document was last reviewed, by whom, and how often it should be.
create table "app_private"."knowledge_document_reviews" (
  "document_id" uuid primary key references "app_private"."knowledge_documents" ("id") on delete cascade,
  "tenant_id" uuid,
  "reviewed_at" timestamptz,
  "reviewed_by" uuid references auth.users (id) on delete set null,
  "review_every_days" integer constraint bsb_knowledge_document_reviews_review_every_days_check check ("review_every_days" >= 1 and "review_every_days" <= 3650),
  "created_at" timestamptz not null default now()
);
create index "knowledge_document_reviews_tenant_idx" on "app_private"."knowledge_document_reviews" ("tenant_id");
create index "knowledge_document_reviews_reviewed_by_idx" on "app_private"."knowledge_document_reviews" ("reviewed_by") where "reviewed_by" is not null;
alter table "app_private"."knowledge_document_reviews" enable row level security;
revoke all on "app_private"."knowledge_document_reviews" from public, anon, authenticated;
grant select on "app_private"."knowledge_document_reviews" to authenticated;
grant all on "app_private"."knowledge_document_reviews" to service_role;
create policy bsb_knowledge_document_reviews_read on "app_private"."knowledge_document_reviews"
  for select to authenticated
  using (exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "app_private"."knowledge_document_reviews"."document_id"));

-- One vote per reader and document. A not helpful vote names a reason.
create table "app_private"."knowledge_feedback" (
  "document_id" uuid not null references "app_private"."knowledge_documents" ("id") on delete cascade,
  "tenant_id" uuid,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "helpful" boolean not null,
  "reason" text constraint bsb_knowledge_feedback_reason_check check ("reason" in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other')),
  "comment" text constraint bsb_knowledge_feedback_comment_check check (length("comment") <= 2000),
  "created_at" timestamptz not null default now(),
  primary key ("document_id", "user_id"),
  constraint bsb_knowledge_feedback_vote_check check ("helpful" or "reason" is not null)
);
create index "knowledge_feedback_tenant_idx" on "app_private"."knowledge_feedback" ("tenant_id");
create index "knowledge_feedback_user_idx" on "app_private"."knowledge_feedback" ("user_id");
alter table "app_private"."knowledge_feedback" enable row level security;
revoke all on "app_private"."knowledge_feedback" from public, anon, authenticated;
grant select, insert, update on "app_private"."knowledge_feedback" to authenticated;
grant all on "app_private"."knowledge_feedback" to service_role;
create policy bsb_knowledge_feedback_read on "app_private"."knowledge_feedback"
  for select to authenticated
  using (exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "app_private"."knowledge_feedback"."document_id"));
create policy bsb_knowledge_feedback_insert on "app_private"."knowledge_feedback"
  for insert to authenticated
  with check (("app_private"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "app_private"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));
create policy bsb_knowledge_feedback_update on "app_private"."knowledge_feedback"
  for update to authenticated
  using (("app_private"."knowledge_feedback"."user_id" = (select auth.uid())) and (select better_supabase.actor_may_write()))
  with check (("app_private"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "app_private"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));

-- The signals the client scores a document on: its status and chunks, when it
-- was last reviewed and is next due, and the votes with their reasons. Runs as
-- the caller, so a document the caller cannot read is not found.
create or replace function "app_private"."knowledge_document_quality"(document_id uuid, default_days integer default 180)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select jsonb_build_object(
    'documentId', x."id",
    'title', x."title",
    'status', x."status",
    'chunkCount', x."chunk_count",
    'updatedAt', x."updated_at",
    'reviewedAt', rv."reviewed_at",
    'reviewEveryDays', coalesce(rv."review_every_days", knowledge_document_quality.default_days),
    'dueAt', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)),
    'stale', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)) < now(),
    'helpful', (select count(*) from "app_private"."knowledge_feedback" v where v."document_id" = x."id" and v."helpful"),
    'notHelpful', (select count(*) from "app_private"."knowledge_feedback" v where v."document_id" = x."id" and not v."helpful"),
    'reasons', coalesce((
      select jsonb_object_agg(g.reason, g.n)
      from (
        select v."reason" as reason, count(*) as n
        from "app_private"."knowledge_feedback" v
        where v."document_id" = x."id" and not v."helpful"
        group by v."reason"
      ) g
    ), '{}'::jsonb)
  )
  into v_result
  from "app_private"."knowledge_documents" x
  left join "app_private"."knowledge_document_reviews" rv on rv."document_id" = x."id"
  where x."id" = knowledge_document_quality.document_id;

  if v_result is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  return v_result;
end;
$$;
revoke execute on function "app_private"."knowledge_document_quality"(uuid, integer) from public, anon;
grant execute on function "app_private"."knowledge_document_quality"(uuid, integer) to authenticated, service_role;

-- The caller's documents of a tenant that are past their review date, oldest
-- first. A document without its own interval uses default_days.
create or replace function "app_private"."stale_knowledge_documents"(tenant uuid, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'documentId', s.id,
    'title', s.title,
    'reviewedAt', s.reviewed_at,
    'dueAt', s.due_at
  ) order by s.due_at, s.id), '[]'::jsonb)
  from (
    select x."id" as id, x."title" as title, rv."reviewed_at" as reviewed_at,
      coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", stale_knowledge_documents.default_days)) as due_at
    from "app_private"."knowledge_documents" x
    left join "app_private"."knowledge_document_reviews" rv on rv."document_id" = x."id"
    where x."tenant_id" = stale_knowledge_documents.tenant
  ) s
  where s.due_at < now();
$$;
revoke execute on function "app_private"."stale_knowledge_documents"(uuid, integer) from public, anon;
grant execute on function "app_private"."stale_knowledge_documents"(uuid, integer) to authenticated, service_role;

-- Marks a document reviewed now, and optionally sets how often it should be.
-- The owner, a manager of the tenant or the service role may review.
-- @bsb-human-only
create or replace function "app_private"."review_knowledge_document"(document_id uuid, every_days integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc record;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."owner_id" as owner
  into v_doc
  from "app_private"."knowledge_documents" x
  where x."id" = review_knowledge_document.document_id;

  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;

  if v_doc.id is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.read'), false))) then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.manage'), false))) then
    raise exception 'not allowed to review this knowledge document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  if review_knowledge_document.every_days is not null and review_knowledge_document.every_days not between 1 and 3650 then
    raise exception 'every_days is between 1 and 3650' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "app_private"."knowledge_document_reviews" ("document_id", "tenant_id", "reviewed_at", "reviewed_by", "review_every_days")
  values (v_doc.id, v_doc.tenant, now(), auth.uid(), review_knowledge_document.every_days)
  on conflict ("document_id") do update set
    "reviewed_at" = excluded."reviewed_at",
    "reviewed_by" = excluded."reviewed_by",
    "review_every_days" = coalesce(excluded."review_every_days", "app_private"."knowledge_document_reviews"."review_every_days");

  return "app_private"."knowledge_document_quality"(v_doc.id);
end;
$$;
revoke execute on function "app_private"."review_knowledge_document"(uuid, integer) from public, anon;
grant execute on function "app_private"."review_knowledge_document"(uuid, integer) to authenticated, service_role;

-- Records the caller's vote on a document they can read, replacing an earlier
-- one. A not helpful vote needs a reason.
create or replace function "app_private"."rate_knowledge_document"(document_id uuid, helpful boolean, reason text default null, comment text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if auth.uid() is null then
    raise exception 'only a signed-in user can rate a document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  select x."tenant_id" into v_tenant
  from "app_private"."knowledge_documents" x
  where x."id" = rate_knowledge_document.document_id;

  if not found then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not rate_knowledge_document.helpful and rate_knowledge_document.reason is null then
    raise exception 'a not helpful vote needs a reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  if rate_knowledge_document.reason is not null and rate_knowledge_document.reason not in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other') then
    raise exception 'unknown reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "app_private"."knowledge_feedback" ("document_id", "tenant_id", "user_id", "helpful", "reason", "comment")
  values (
    rate_knowledge_document.document_id,
    v_tenant,
    auth.uid(),
    rate_knowledge_document.helpful,
    case when rate_knowledge_document.helpful then null else rate_knowledge_document.reason end,
    rate_knowledge_document.comment
  )
  on conflict ("document_id", "user_id") do update set
    "helpful" = excluded."helpful",
    "reason" = excluded."reason",
    "comment" = excluded."comment",
    "created_at" = now();

  return "app_private"."knowledge_document_quality"(rate_knowledge_document.document_id);
end;
$$;
revoke execute on function "app_private"."rate_knowledge_document"(uuid, boolean, text, text) from public, anon;
grant execute on function "app_private"."rate_knowledge_document"(uuid, boolean, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."knowledge_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("tenant_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "app_private"."knowledge_collection_readable"("collection_id")))
  );
create policy bsb_tenant_scope_insert on "app_private"."knowledge_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."knowledge_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."knowledge_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."knowledge_document_reviews" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "app_private"."knowledge_document_reviews"."document_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."knowledge_document_reviews" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."knowledge_document_reviews" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."knowledge_document_reviews" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."knowledge_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "app_private"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."knowledge_feedback" as restrictive
  for insert to public
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("app_private"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "app_private"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_update on "app_private"."knowledge_feedback" as restrictive
  for update to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("app_private"."knowledge_feedback"."user_id" = (select auth.uid()))
  )
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("app_private"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "app_private"."knowledge_documents" doc where doc."id" = "app_private"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_delete on "app_private"."knowledge_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."knowledge_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("app_private"."knowledge_collection_readable"("id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."knowledge_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."knowledge_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."knowledge_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."knowledge_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."knowledge_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What knowledge declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_knowledge"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"knowledge","level":3,"operations":{"read":"knowledge.read","write":"knowledge.write","manage":"knowledge.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_knowledge"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_knowledge"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block-data knowledge
-- @bsb-hash sha256:d9171447297f9e6ed108a4d70cedd38a4799e0559afcbd52a1956c99df13dd84
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block knowledge@11 managed
-- @bsb-hash sha256:29e948aa6c3665957d17c6b13f579cee9175ea14af14bdb7990901df1e568cce
-- Documents and chunks for retrieval with an embedding and a tsvector each, scoped to an organization, agent, project, chat, user or record (subject) and grouped into collections with a visibility, a priority and grants, plus system documents shared with every tenant; hybrid search with reciprocal rank fusion, chunks that keep their embedding when unchanged, and an embed job per document when jobs is installed. With ai-files and jobs, queue_knowledge_file ingests a file through a job.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Collections group documents. automatic ones show up in every search of
-- their tenant, restricted ones only for their grants and admins, disabled
-- ones in no search. A collection without a tenant is a system collection.
-- audience says who its documents may be quoted to: a search names the
-- audiences it answers for and reads no other collection.
create table "better_supabase"."knowledge_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_knowledge_collections_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text,
  "visibility" text not null default 'automatic' constraint bsb_knowledge_collections_visibility_check check ("visibility" in ('automatic', 'restricted', 'disabled')),
  "audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check check ("audience" ~ '^[a-z0-9][a-z0-9_-]{0,49}$'),
  "priority" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index knowledge_collections_name_key on "better_supabase"."knowledge_collections" ("tenant_id", "name") nulls not distinct;
create index knowledge_collections_created_by_idx on "better_supabase"."knowledge_collections" ("created_by");
alter table "better_supabase"."knowledge_collections" enable row level security;
revoke all on "better_supabase"."knowledge_collections" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_collections" to authenticated;
grant all on "better_supabase"."knowledge_collections" to service_role;

create table "better_supabase"."knowledge_collection_grants" (
  "collection_id" uuid not null references "better_supabase"."knowledge_collections" ("id") on delete cascade,
  "tenant_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "created_at" timestamptz not null default now(),
  constraint bsb_knowledge_collection_grants_check check (("user_id" is null) <> ("team_id" is null))
);
create unique index knowledge_collection_grants_key on "better_supabase"."knowledge_collection_grants" ("collection_id", "user_id", "team_id") nulls not distinct;
create index knowledge_collection_grants_user_idx on "better_supabase"."knowledge_collection_grants" ("user_id") where "user_id" is not null;
create index knowledge_collection_grants_tenant_idx on "better_supabase"."knowledge_collection_grants" ("tenant_id") where "tenant_id" is not null;
alter table "better_supabase"."knowledge_collection_grants" enable row level security;
revoke all on "better_supabase"."knowledge_collection_grants" from public, anon, authenticated;
grant all on "better_supabase"."knowledge_collection_grants" to service_role;

-- Security definer, so the documents policy can check grants the caller
-- can't select.
create or replace function "better_supabase"."knowledge_collection_readable"(collection_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."knowledge_collections" c
    where c."id" = knowledge_collection_readable.collection_id
      and (c."tenant_id" is null or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.read'), false))
      and (c."visibility" = 'automatic'
        or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (c."tenant_id" is not null and coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.manage'), false)))
        or exists (
          select 1 from "better_supabase"."knowledge_collection_grants" x
          where x."collection_id" = c."id" and (x."user_id" = auth.uid())
        ))
  )
$$;
revoke execute on function "better_supabase"."knowledge_collection_readable"(uuid) from public, anon;
grant execute on function "better_supabase"."knowledge_collection_readable"(uuid) to authenticated, service_role;
create policy bsb_knowledge_collections_read on "better_supabase"."knowledge_collections"
  for select to authenticated
  using ("better_supabase"."knowledge_collection_readable"("id"));

-- Creates a collection. A tenant's admins create its collections; only the
-- service role creates a system collection (tenant null).

create or replace function "better_supabase"."create_knowledge_collection"(
  tenant uuid,
  name text,
  description text default null,
  visibility text default 'automatic',
  priority integer default 0,
  audience text default 'internal'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_knowledge_collection.tenant is not null and coalesce(better_supabase.can('tenant', create_knowledge_collection.tenant, 'knowledge.manage'), false))) then
    raise exception 'only admins add knowledge collections' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_collection.visibility is null or create_knowledge_collection.visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', create_knowledge_collection.visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  if create_knowledge_collection.audience is null or create_knowledge_collection.audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', create_knowledge_collection.audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  insert into "better_supabase"."knowledge_collections" ("tenant_id", "name", "description", "visibility", "audience", "priority", "created_by")
  values (create_knowledge_collection.tenant, create_knowledge_collection.name, create_knowledge_collection.description, create_knowledge_collection.visibility, create_knowledge_collection.audience, coalesce(create_knowledge_collection.priority, 0), auth.uid())
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) to authenticated, service_role;

-- Changes the name, description, visibility, audience or priority a patch names.
create or replace function "better_supabase"."update_knowledge_collection"(collection_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_visibility text := coalesce(update_knowledge_collection.patch ->> 'visibility', 'automatic');
  v_audience text := update_knowledge_collection.patch ->> 'audience';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = update_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', update_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if update_knowledge_collection.patch ? 'visibility' then
  if v_visibility is null or v_visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', v_visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  end if;
  if update_knowledge_collection.patch ? 'audience' then
  if v_audience is null or v_audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', v_audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  end if;
  update "better_supabase"."knowledge_collections" x set
    "name" = coalesce(update_knowledge_collection.patch ->> 'name', x."name"),
    "description" = case when update_knowledge_collection.patch ? 'description' then update_knowledge_collection.patch ->> 'description' else x."description" end,
    "visibility" = case when update_knowledge_collection.patch ? 'visibility' then v_visibility else x."visibility" end,
    "audience" = case when update_knowledge_collection.patch ? 'audience' then v_audience else x."audience" end,
    "priority" = coalesce((update_knowledge_collection.patch ->> 'priority')::integer, x."priority"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) to authenticated, service_role;

-- Deletes a collection; its documents stay, without a collection.
create or replace function "better_supabase"."delete_knowledge_collection"(collection_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = delete_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', delete_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  delete from "better_supabase"."knowledge_collections" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_collection"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant, system ones included,
-- highest priority first.
create or replace function "better_supabase"."list_knowledge_collections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."priority" desc, x."name"), '[]')
  from "better_supabase"."knowledge_collections" x
  where x."tenant_id" = list_knowledge_collections.tenant or x."tenant_id" is null
$$;
revoke execute on function "better_supabase"."list_knowledge_collections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collections"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant as a keyset page (ADR 1077),
-- system ones included, highest priority first. filters is { visibility (a
-- value or a list), search (name, description), sort (priority, name,
-- createdAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. audience filters like visibility.
create or replace function "better_supabase"."page_knowledge_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_collections.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility', 'audience') then
      raise exception 'facet is one of visibility, audience' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text when 'audience' then (x."audience")::text end) as v
      from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('priority', 'name', 'createdAt') then
    raise exception 'sort is one of priority, name, createdAt' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller can read, or null.
create or replace function "better_supabase"."get_knowledge_collection"(collection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_collections" x where x."id" = get_knowledge_collection.collection_id
$$;
revoke execute on function "better_supabase"."get_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_collection"(uuid) to authenticated, service_role;

-- Grants a user or a team a restricted collection, or revokes it. Returns
-- whether anything changed. The grant keeps the collection's tenant.
create or replace function "better_supabase"."set_knowledge_collection_grant"(collection_id uuid, user_id uuid default null, team_id text default null, granted boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = set_knowledge_collection_grant.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', set_knowledge_collection_grant.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if (set_knowledge_collection_grant.user_id is null) = (set_knowledge_collection_grant.team_id is null) then
    raise exception 'name a user or a team' using errcode = '22023', hint = 'KNOWLEDGE_GRANT';
  end if;
  if set_knowledge_collection_grant.granted then
    insert into "better_supabase"."knowledge_collection_grants" ("collection_id", "tenant_id", "user_id", "team_id")
    values (v_row."id", v_row."tenant_id", set_knowledge_collection_grant.user_id, set_knowledge_collection_grant.team_id)
    on conflict do nothing;
  else
    delete from "better_supabase"."knowledge_collection_grants" x
    where x."collection_id" = v_row."id"
      and x."user_id" is not distinct from set_knowledge_collection_grant.user_id
      and x."team_id" is not distinct from set_knowledge_collection_grant.team_id;
  end if;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) to authenticated, service_role;

-- The grants of a collection, for its admins.
create or replace function "better_supabase"."list_knowledge_collection_grants"(collection_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = list_knowledge_collection_grants.collection_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', list_knowledge_collection_grants.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('user_id', x."user_id", 'team_id', x."team_id", 'created_at', x."created_at") order by x."created_at"), '[]')
    from "better_supabase"."knowledge_collection_grants" x where x."collection_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) to authenticated, service_role;

-- Documents for retrieval: uploaded files, pasted text and synced rows, split
-- into chunks with an embedding and a tsvector each. The app chunks and
-- embeds; the database stores, scopes and searches.
create table "better_supabase"."knowledge_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "owner_id" uuid references auth.users (id) on delete cascade,
  "scope" text not null default 'user' constraint bsb_knowledge_documents_scope_check check ("scope" in ('organization', 'agent', 'project', 'chat', 'user', 'subject')),
  "scope_id" uuid,
  "file_id" uuid,
  "title" text not null constraint bsb_knowledge_documents_title_check check (length("title") >= 1 and length("title") <= 500),
  "source" text,
  "metadata" jsonb not null default '{}' constraint bsb_knowledge_documents_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "status" text not null default 'pending' constraint bsb_knowledge_documents_status_check check ("status" in ('pending', 'ready', 'failed')),
  "error" text,
  "chunk_count" integer not null default 0,
  "embedding_model" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_knowledge_documents_check check (("scope" in ('organization', 'subject')) = ("scope_id" is null)),
  constraint bsb_knowledge_documents_system_check check ("tenant_id" is not null or ("scope" = 'organization' and "owner_id" is null))
);
alter table "better_supabase"."knowledge_documents" add column "collection_id" uuid references "better_supabase"."knowledge_collections" ("id") on delete set null;
alter table "better_supabase"."knowledge_documents" add column "subject_type" text constraint bsb_knowledge_documents_subject_type_check check (length("subject_type") >= 1 and length("subject_type") <= 100);
alter table "better_supabase"."knowledge_documents" add column "subject_id" text constraint bsb_knowledge_documents_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200);
alter table "better_supabase"."knowledge_documents" add constraint bsb_knowledge_documents_subject_check check (("scope" = 'subject') = ("subject_type" is not null and "subject_id" is not null));
create index knowledge_documents_subject_idx on "better_supabase"."knowledge_documents" ("subject_type", "subject_id") where "subject_type" is not null;
create index knowledge_documents_tenant_idx on "better_supabase"."knowledge_documents" ("tenant_id", "scope", "scope_id");
create index knowledge_documents_owner_idx on "better_supabase"."knowledge_documents" ("owner_id") where "owner_id" is not null;
create index knowledge_documents_collection_idx on "better_supabase"."knowledge_documents" ("collection_id") where "collection_id" is not null;
create index knowledge_documents_file_idx on "better_supabase"."knowledge_documents" ("file_id") where "file_id" is not null;
create index knowledge_documents_pending_idx on "better_supabase"."knowledge_documents" ("updated_at") where "status" = 'pending';
alter table "better_supabase"."knowledge_documents" enable row level security;
revoke all on "better_supabase"."knowledge_documents" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_documents" to authenticated;
grant all on "better_supabase"."knowledge_documents" to service_role;
create policy bsb_knowledge_documents_read on "better_supabase"."knowledge_documents"
  for select to authenticated
  using (("tenant_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")));

-- A chunk is visible when its document is, so search inherits the scopes.
-- context is a prefix that places the chunk in its document (a title, a
-- heading path, a sentence a model wrote): the embedding and the full-text
-- index cover it with the content, and a hit returns it apart. language is the
-- text search configuration of the chunk, one of options.languages.
create table "better_supabase"."knowledge_chunks" (
  "document_id" uuid not null references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "idx" integer not null constraint bsb_knowledge_chunks_idx_check check ("idx" >= 0),
  "content" text not null constraint bsb_knowledge_chunks_content_check check (length("content") > 0),
  "context" text constraint bsb_knowledge_chunks_context_check check (length("context") <= 4000),
  "language" text not null default 'simple' constraint bsb_knowledge_chunks_language_check check ("language" in ('simple')),
  "token_count" integer,
  "embedding" extensions.vector(1536),
  "embedding_model" text,
  "embedding_hash" text,
  "metadata" jsonb not null default '{}',
  "tsv" tsvector generated always as (to_tsvector('simple'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end)) stored,
  primary key ("document_id", "idx")
);
create index knowledge_chunks_embedding_idx on "better_supabase"."knowledge_chunks" using hnsw ("embedding" extensions.vector_cosine_ops);
create index knowledge_chunks_tsv_idx on "better_supabase"."knowledge_chunks" using gin ("tsv");
create index knowledge_chunks_pending_idx on "better_supabase"."knowledge_chunks" ("document_id", "idx") where "embedding" is null;
alter table "better_supabase"."knowledge_chunks" enable row level security;
revoke all on "better_supabase"."knowledge_chunks" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_chunks" to authenticated;
grant all on "better_supabase"."knowledge_chunks" to service_role;
create policy bsb_knowledge_chunks_read on "better_supabase"."knowledge_chunks"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "document_id"));

-- Creates a document for the caller (or for owner, as the service role).
-- Organization and agent knowledge needs the manage permission. Only the
-- service role creates a system document (tenant null, organization scope).
-- A document joins a collection of its tenant, or a system collection.
-- Subject knowledge names a record (subject_type, subject_id) of the tenant
-- that the caller can read, and is read only by those who can read it.

create or replace function "better_supabase"."create_knowledge_document"(
  tenant uuid,
  title text,
  scope text default 'user',
  scope_id uuid default null,
  file_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then create_knowledge_document.owner else auth.uid() end;
  v_scope_id uuid := create_knowledge_document.scope_id;
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and (auth.uid() is null or create_knowledge_document.tenant is null or not coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.write'), false)) then
    raise exception 'you may not add knowledge here' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.tenant is null then
    v_owner := null;
  end if;
  if create_knowledge_document.collection_id is not null and not exists (
    select 1 from "better_supabase"."knowledge_collections" kc
    where kc."id" = create_knowledge_document.collection_id
      and (kc."tenant_id" is null or kc."tenant_id" = create_knowledge_document.tenant)
      and "better_supabase"."knowledge_collection_readable"(kc."id")
  ) then
    raise exception 'collection % not found', create_knowledge_document.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if create_knowledge_document.scope in ('organization', 'agent') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.manage'), false)) then
    raise exception 'only admins add % knowledge', create_knowledge_document.scope using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.scope = 'user' then
    v_scope_id := coalesce(v_scope_id, v_owner);
    if v_scope_id is null or v_scope_id is distinct from v_owner then
      raise exception 'user knowledge belongs to its owner' using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
    end if;
  end if;
  if create_knowledge_document.scope is null
    or create_knowledge_document.scope not in ('organization', 'agent', 'project', 'chat', 'user')
    or (create_knowledge_document.scope in ('organization', 'subject')) <> (v_scope_id is null) then
    raise exception '% knowledge needs %', create_knowledge_document.scope, case when create_knowledge_document.scope in ('organization', 'subject') then 'no scope_id' else 'a scope_id' end using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
  end if;
  if (create_knowledge_document.scope = 'subject') <> (create_knowledge_document.subject_type is not null and create_knowledge_document.subject_id is not null)
    or (create_knowledge_document.scope <> 'subject' and (create_knowledge_document.subject_type is not null or create_knowledge_document.subject_id is not null)) then
    raise exception 'subject knowledge needs subject_type and subject_id, and other scopes neither' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if create_knowledge_document.scope = 'chat' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or false) then
    raise exception 'chat % not found', v_scope_id using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "better_supabase"."knowledge_documents" ("tenant_id", "owner_id", "scope", "scope_id", "file_id", "title", "collection_id", "source", "metadata", "subject_type", "subject_id")
  values (create_knowledge_document.tenant, v_owner, create_knowledge_document.scope, v_scope_id, create_knowledge_document.file_id, create_knowledge_document.title, create_knowledge_document.collection_id, create_knowledge_document.source, coalesce(create_knowledge_document.metadata, '{}'), create_knowledge_document.subject_type, create_knowledge_document.subject_id)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) to authenticated, service_role;

-- Replaces a document's chunks. A chunk whose text is unchanged keeps its
-- embedding unless the model changed; the rest wait for the embed job.
-- chunks is a list of {content, context, language, tokens, metadata}, or
-- {"items": list}. A chunk whose context changed is embedded again, since its
-- vector covers the context.
create or replace function "better_supabase"."write_knowledge_chunks"(document_id uuid, chunks jsonb, model text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
  v_count integer;
  v_keep boolean;
  v_items jsonb := case when jsonb_typeof(write_knowledge_chunks.chunks) = 'object' then write_knowledge_chunks.chunks -> 'items' else write_knowledge_chunks.chunks end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = write_knowledge_chunks.document_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    raise exception 'document % not found', document_id using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;
  if coalesce(jsonb_typeof(v_items), '') <> 'array' or jsonb_array_length(v_items) > 10000 then
    raise exception 'chunks must be an array of at most 10000 chunks' using errcode = '22023', hint = 'KNOWLEDGE_CHUNKS';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_items) e
    where e.value ->> 'language' is not null and e.value ->> 'language' not in ('simple')
  ) then
    raise exception 'a chunk names a language outside options.languages' using errcode = '22023', hint = 'KNOWLEDGE_LANGUAGE';
  end if;
  v_count := jsonb_array_length(v_items);
  v_keep := write_knowledge_chunks.model is not distinct from v_row."embedding_model" or write_knowledge_chunks.model is null;
  insert into "better_supabase"."knowledge_chunks" as t ("document_id", "idx", "content", "context", "language", "token_count", "metadata")
  select v_row."id", (e.ord - 1)::integer, e.value ->> 'content', nullif(e.value ->> 'context', ''), coalesce(e.value ->> 'language', 'simple'), (e.value ->> 'tokens')::integer, coalesce(e.value -> 'metadata', '{}')
  from jsonb_array_elements(v_items) with ordinality e(value, ord)
  on conflict ("document_id", "idx") do update set
    "content" = excluded."content",
    "context" = excluded."context",
    "language" = excluded."language",
    "token_count" = excluded."token_count",
    "metadata" = excluded."metadata",
    "embedding" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding" end,
    "embedding_model" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_model" end,
    "embedding_hash" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_hash" end;
  delete from "better_supabase"."knowledge_chunks" x where x."document_id" = v_row."id" and x."idx" >= v_count;
  update "better_supabase"."knowledge_documents" x set
    "status" = case when exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is null) then 'pending' else 'ready' end,
    "error" = null,
    "chunk_count" = v_count,
    "embedding_model" = coalesce(write_knowledge_chunks.model, x."embedding_model"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'pending' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) to authenticated, service_role;

create or replace function "better_supabase"."get_knowledge_document"(document_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_documents" x where x."id" = get_knowledge_document.document_id
$$;
revoke execute on function "better_supabase"."get_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_document"(uuid) to authenticated, service_role;

-- The documents the caller can read in a tenant, newest first. With a
-- collection, its documents, system ones included. With a record, the
-- subject knowledge about it.

create or replace function "better_supabase"."list_knowledge_documents"(
  tenant uuid,
  scope text default null,
  scope_id uuid default null,
  max_rows integer default 100,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."created_at" desc), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y
    where (y."tenant_id" = list_knowledge_documents.tenant or (y."tenant_id" is null and list_knowledge_documents.collection_id is not null))
      and (list_knowledge_documents.collection_id is null or y."collection_id" = list_knowledge_documents.collection_id)
      and (list_knowledge_documents.scope is null or y."scope" = list_knowledge_documents.scope)
      and (list_knowledge_documents.scope_id is null or y."scope_id" = list_knowledge_documents.scope_id)
      and (list_knowledge_documents.subject_type is null or y."subject_type" = list_knowledge_documents.subject_type)
      and (list_knowledge_documents.subject_id is null or y."subject_id" = list_knowledge_documents.subject_id)
    order by y."created_at" desc
    limit least(greatest(list_knowledge_documents.max_rows, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) to authenticated, service_role;

-- The documents the caller can read in a tenant as a keyset page (ADR 1077).
-- filters is { collectionId (one uuid), scopeId (one uuid), subjectType, subjectId,
-- scope (a value or a list), status (a value or a list), search (title), sort
-- (createdAt, title), direction, facet, count, limit, after, paged,
-- total, totalCap }. With a collection, its documents, system ones included.
create or replace function "better_supabase"."page_knowledge_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_collection text := nullif(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters #>> '{collectionId,0}' else v_filters ->> 'collectionId' end, '');
  v_scope_id text := nullif(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters #>> '{scopeId,0}' else v_filters ->> 'scopeId' end, '');
  v_subject_type text := nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '');
  v_subject_id text := nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '');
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
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters -> 'collectionId' when jsonb_typeof(v_filters -> 'collectionId') in ('string', 'number') then jsonb_build_array(v_filters -> 'collectionId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') or exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters -> 'scopeId' when jsonb_typeof(v_filters -> 'scopeId') in ('string', 'number') then jsonb_build_array(v_filters -> 'scopeId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'collectionId and scopeId are uuids' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('scope', 'status') then
      raise exception 'facet is one of scope, status' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'scope' then (x."scope")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'title') then
    raise exception 'sort is one of createdAt, title' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_knowledge_document"(document_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = delete_knowledge_document.document_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    return false;
  end if;
  delete from "better_supabase"."knowledge_documents" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_document"(uuid) to authenticated, service_role;

-- Hybrid search over the chunks the caller can read: the vector and the
-- full-text rankings fused with reciprocal rank fusion (k = 60), or their
-- scores with text_weight. Up to
-- 10000 searched chunks are all compared. More go through the index, whose
-- iterative scan gives up after hnsw.max_scan_tuples rows of every tenant, so
-- they are compared as well when it finds too few. scopes is a
-- list of {"scope", "id"} objects ({"scope": "subject", "type", "id"} for a
-- record), or {"items": list}; null searches every scope. collections limits it to those collections. System documents count
-- in every tenant, disabled collections in none, and a collection with a
-- higher priority ranks its chunks first, or ranks them by score alone when
-- priority_order is false.
-- audiences names who the answer is for. Only collections with one of those
-- audiences are read, and a document outside any collection counts as
-- 'internal'. The filter holds for every caller, the service role
-- included, and a search that names no audience fails with
-- KNOWLEDGE_AUDIENCE_REQUIRED.
-- The text half matches a chunk that holds any term of the query, in the
-- chunk's own language, and ranks by cover density. With a query embedding a
-- text hit needs at least half of the terms. Stop words of every configured
-- language are dropped from the query first.
-- Returns a JSON array of {document_id, idx, chunk_id, organization_id,
-- collection_id, content, context, language, metadata, title, source, score,
-- similarity}; chunk_id is the document id and idx joined by '#', and organization_id is null for a
-- system document. similarity is the cosine similarity to the query
-- embedding, or null when the chunk has no vector of the query's model; a hit
-- whose similarity is known and below min_similarity is dropped. neighbours
-- adds to each hit the chunks up to that many places before and after it in
-- its document, as {idx, chunk_id, content}, at most 5 each way.
-- text_weight fuses scores instead of ranks when the search has a query
-- embedding: score is the similarity plus text_weight (0 to 1) times the share
-- of the query's terms the chunk holds. Rank fusion lets the best text hit
-- pass a closer vector hit; score fusion keeps the vector order unless the
-- text difference outweighs the similarity difference.
-- The custom plan setting lets the planner fold the null
-- collections parameter, so the collection filter can use its index. A
-- query embedding needs the model that made it: only chunks of documents
-- embedded by that model are compared, since vectors of two models live in
-- different spaces. ef_search sets hnsw.ef_search for this call: a higher value
-- finds more of the true neighbours and takes longer.

create or replace function "better_supabase"."knowledge_search"(
  tenant uuid,
  query_embedding extensions.vector default null,
  query_text text default null,
  scopes jsonb default null,
  k integer default 8,
  filter jsonb default null,
  collections uuid[] default null,
  priority_order boolean default true,
  model text default null,
  ef_search integer default null,
  audiences text[] default null,
  min_similarity double precision default null,
  neighbours integer default 0,
  text_weight double precision default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
set plan_cache_mode = force_custom_plan
as $$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_neighbours integer := least(greatest(coalesce(knowledge_search.neighbours, 0), 0), 5);
  v_text_weight double precision := case when knowledge_search.query_embedding is not null and knowledge_search.text_weight is not null then least(greatest(knowledge_search.text_weight, 0), 1) end;
  v_rows jsonb;
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if coalesce(cardinality(knowledge_search.audiences), 0) = 0 then
    raise exception 'a knowledge search names the audiences it answers for' using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE_REQUIRED';
  end if;
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(knowledge_search.ef_search, 1), 1000)::text, true);
  end if;
  with docs as materialized (
    select x."id" as id, x."tenant_id" as doc_tenant, x."title" as title, x."source" as source, x."collection_id" as collection_id, x."embedding_model" as model, x."chunk_count" as chunks, coalesce((select kc."priority" from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id"), 0) as priority from "better_supabase"."knowledge_documents" x
    where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter)
  ),
  index_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
    from "better_supabase"."knowledge_chunks" t
    where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter) and x."embedding_model" = knowledge_search.model)
      and (select coalesce(sum(docs.chunks), 0) from docs where docs.model = knowledge_search.model) > 10000
    order by t."embedding" operator(extensions.<=>) knowledge_search.query_embedding
    limit v_candidates
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= v_candidates
    union all
    select * from (
      select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
      from "better_supabase"."knowledge_chunks" t
      where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" = any(array(select docs.id from docs where docs.model = knowledge_search.model))
      order by (t."embedding" operator(extensions.<=>) knowledge_search.query_embedding) + 0
      limit v_candidates
    ) e where (select count(*) from index_hits) < v_candidates
  ),
  vector_ranked as (
    select h.document_id, h.idx, h.distance, row_number() over (order by h.distance, h.document_id, h.idx) as rank from vector_hits h
  ),
  terms as materialized (
    select w.term
    from unnest(tsvector_to_array(to_tsvector('simple'::regconfig, coalesce(knowledge_search.query_text, '')))) w(term)
    where w.term !~ '[''\\]'
      and length(to_tsvector('simple'::regconfig, w.term)) > 0
  ),
  queries as materialized (
    select l.language,
      to_tsquery(l.config, string_agg('''' || terms.term || '''', ' | ')) as query,
      array_agg(to_tsquery(l.config, '''' || terms.term || '''')) as term_queries
    from terms cross join (values ('simple', 'simple'::regconfig)) l(language, config)
    group by l.language, l.config
  ),
  text_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, ts_rank_cd(t."tsv", q.query, 1) as text_score,
      held.terms::double precision / cardinality(q.term_queries) as coverage
    from "better_supabase"."knowledge_chunks" t join queries q on q.language = t."language"
    cross join lateral (
      select count(*) as terms from unnest(q.term_queries) term(query) where t."tsv" @@ term.query
    ) held
    where t."tsv" @@ q.query
      and t."document_id" in (select docs.id from docs)
      and (knowledge_search.query_embedding is null or held.terms * 2 >= cardinality(q.term_queries))
    order by text_score desc, document_id, idx
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, x.coverage, row_number() over (order by x.text_score desc, x.document_id, x.idx) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx, v.distance, coalesce(x.coverage, 0) as coverage,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as rank_score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  ),
  scored as (
    select f.document_id, f.idx, f.rank_score, f.coverage, t."document_id"::text || '#' || t."idx"::text as chunk_id, t."content" as content, t."context" as context, t."language" as language,
      t."metadata" as metadata, docs.title, docs.source, docs.collection_id, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority,
      case when knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model and docs.model = knowledge_search.model
        then (1 - coalesce(f.distance, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding))::double precision end as similarity
    from fused f
    join "better_supabase"."knowledge_chunks" t on t."document_id" = f.document_id and t."idx" = f.idx
    join docs on docs.id = f.document_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.chunk_id, 'organization_id', r.doc_tenant, 'collection_id', r.collection_id, 'content', r.content, 'context', r.context, 'language', r.language, 'metadata', r.metadata, 'title', r.title, 'source', r.source, 'score', r.score, 'similarity', r.similarity)
    || case when v_neighbours > 0 then jsonb_build_object('neighbours', (
      select coalesce(jsonb_agg(jsonb_build_object('idx', n."idx", 'chunk_id', n."document_id"::text || '#' || n."idx"::text, 'content', n."content") order by n."idx"), '[]')
      from "better_supabase"."knowledge_chunks" n
      where n."document_id" = r.document_id and n."idx" between r.idx - v_neighbours and r.idx + v_neighbours and n."idx" <> r.idx
    )) else '{}'::jsonb end
    order by r.rank_priority desc, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select s.*, (case when v_text_weight is null then s.rank_score else coalesce(s.similarity, 0) + v_text_weight * s.coverage end)::double precision as score
    from scored s
    where s.similarity is null or s.similarity >= coalesce(knowledge_search.min_similarity, -1)
    order by s.rank_priority desc, score desc, s.document_id, s.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) from public, anon;
grant execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) to authenticated, service_role;

-- How much of the true result the approximate index finds: takes a random
-- sample of stored chunks as queries, runs the vector part of
-- knowledge_search for each, and compares it with an exact search. recall_bps is the
-- average share of the k nearest chunks it found, worst_bps the lowest. A chunk
-- as near as the k-th counts, so duplicates don't lower it. index_used is false
-- for a tenant of up to 10000 chunks, which is searched exactly, and when
-- Postgres chose an exact plan by itself.
-- The exact half reads every chunk of the tenant, so run it off peak.
create or replace function "better_supabase"."probe_knowledge_recall"(tenant uuid default null, sample integer default 50, k integer default 8, ef_search integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    raise exception 'sample must be from 1 to 1000' using errcode = '22023', hint = 'KNOWLEDGE_INVALID';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(probe_knowledge_recall.ef_search, 1), 1000)::text, true);
  end if;
  for v_row in
    select t."document_id" as document_id, t."idx" as idx, t."embedding" as embedding, x."embedding_model" as model
    from "better_supabase"."knowledge_chunks" t join "better_supabase"."knowledge_documents" x on x."id" = t."document_id"
    where t."embedding" is not null and x."embedding_model" is not null and t."embedding_model" = x."embedding_model"
      and (x."tenant_id" = probe_knowledge_recall.tenant or x."tenant_id" is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      execute 'select ' || $query$(select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000$query$
        into v_index_used using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := v_index_used and position('embedding_idx' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with vector_hits as (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit $6
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$$;
revoke execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) to service_role;

-- The chunks of a document still waiting for an embedding, for the worker,
-- with the md5 of each content it passes back to set_knowledge_embeddings.
-- content is what the worker embeds: the chunk's context, a blank line and
-- its content, or the content alone.
create or replace function "better_supabase"."pending_knowledge_chunks"(document_id uuid, batch integer default 64)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('idx', x."idx", 'content', case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end, 'hash', md5(case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end)) order by x."idx"), '[]')
  from (
    select * from "better_supabase"."knowledge_chunks" y
    where y."document_id" = pending_knowledge_chunks.document_id and y."embedding" is null
    order by y."idx"
    limit least(greatest(pending_knowledge_chunks.batch, 1), 2048)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) to service_role;

-- Stores embeddings ([{"idx", "hash", "embedding"}], or {"items": list}) and marks the
-- document ready once no chunk is missing one. Returns how many chunks still wait.
-- hash is the md5 of the content that was embedded: a chunk rewritten since
-- then keeps waiting instead of taking a vector of its old text. Every
-- embedding is pinned to a model: the call names it unless the document
-- already has one, and a document keeps one model, so another model is
-- refused while chunks still hold vectors of the first (reembed clears them).
create or replace function "better_supabase"."set_knowledge_embeddings"(document_id uuid, embeddings jsonb, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer;
  v_model text;
  v_effective_model text;
  v_items jsonb := case when jsonb_typeof(set_knowledge_embeddings.embeddings) = 'object' then set_knowledge_embeddings.embeddings -> 'items' else set_knowledge_embeddings.embeddings end;
begin
  select x."embedding_model" into v_model from "better_supabase"."knowledge_documents" x where x."id" = set_knowledge_embeddings.document_id for update;
  v_effective_model := coalesce(set_knowledge_embeddings.model, v_model);
  if v_effective_model is null then
    raise exception 'embeddings need the model that made them' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  if set_knowledge_embeddings.model is not null and v_model is not null
    and set_knowledge_embeddings.model is distinct from v_model then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, v_model, set_knowledge_embeddings.model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  if exists (select 1 from "better_supabase"."knowledge_chunks" t where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is not null and t."embedding_model" is distinct from v_effective_model) then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, coalesce(v_model, 'another model'), v_effective_model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  update "better_supabase"."knowledge_chunks" t set
    "embedding" = (e.value ->> 'embedding')::extensions.vector(1536),
    "embedding_model" = v_effective_model,
    "embedding_hash" = e.value ->> 'hash'
  from jsonb_array_elements(coalesce(v_items, '[]')) e
  where t."document_id" = set_knowledge_embeddings.document_id and t."idx" = (e.value ->> 'idx')::integer
    and md5(case when t."context" is null then t."content" else t."context" || E'\n\n' || t."content" end) = e.value ->> 'hash';
  select count(*)::integer into v_remaining from "better_supabase"."knowledge_chunks" t
  where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is null;
  update "better_supabase"."knowledge_documents" x set
    "status" = case when v_remaining = 0 then 'ready' else x."status" end,
    "embedding_model" = v_effective_model,
    "updated_at" = now()
  where x."id" = set_knowledge_embeddings.document_id;
  return v_remaining;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) to service_role;

create or replace function "better_supabase"."fail_knowledge_document"(document_id uuid, error text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  update "better_supabase"."knowledge_documents" x set "status" = 'failed', "error" = left(fail_knowledge_document.error, 2000), "updated_at" = now()
  where x."id" = fail_knowledge_document.document_id
  returning true
$$;
revoke execute on function "better_supabase"."fail_knowledge_document"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_knowledge_document"(uuid, text) to service_role;

-- Documents waiting for embeddings, oldest first, for a drain without jobs.
create or replace function "better_supabase"."pending_knowledge_documents"(batch integer default 10)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x."id" order by x."updated_at"), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y where y."status" = 'pending'
    order by y."updated_at"
    limit least(greatest(pending_knowledge_documents.batch, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_documents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_documents"(integer) to service_role;

-- Clears the embeddings of a tenant's documents (all tenants when null)
-- that another model embedded, so the worker embeds them again.
create or replace function "better_supabase"."reembed_knowledge"(tenant uuid default null, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    update "better_supabase"."knowledge_documents" x set "status" = 'pending', "embedding_model" = reembed_knowledge.model, "updated_at" = now()
    where (reembed_knowledge.tenant is null or x."tenant_id" = reembed_knowledge.tenant)
      and (reembed_knowledge.model is null or x."embedding_model" is distinct from reembed_knowledge.model or exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is not null and p."embedding_model" is distinct from reembed_knowledge.model))
      and x."chunk_count" > 0
    returning x."id"
  loop
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null where t."document_id" = v_id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reembed_knowledge"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reembed_knowledge"(uuid, text) to service_role;

-- Counts distinct documents with at least one stored vector, grouped by
-- embedding model.
create or replace function "better_supabase"."count_knowledge_embedded_by_model"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object('model', m.model, 'documents', m.documents) order by m.model nulls last),
    '[]'::jsonb
  )
  from (
    select coalesce(t."embedding_model", x."embedding_model") as model,
      count(distinct x."id")::integer as documents
    from "better_supabase"."knowledge_documents" x
    join "better_supabase"."knowledge_chunks" t on t."document_id" = x."id"
    where t."embedding" is not null
      and (count_knowledge_embedded_by_model.tenant is null or x."tenant_id" = count_knowledge_embedded_by_model.tenant)
    group by 1
  ) m
$$;
revoke execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) to service_role;

-- Clears stored vectors matching source_model (or not matching target_model
-- when source_model is null) in one transaction and returns { documents, chunks }.
-- Retries are no-ops because only chunks with stored vectors are updated.
create or replace function "better_supabase"."invalidate_knowledge_embeddings"(
  tenant uuid default null,
  source_model text default null,
  target_model text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_ids uuid[];
  v_id uuid;
  v_documents integer := 0;
  v_chunks integer := 0;
begin
  with cleared as (
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null
    from "better_supabase"."knowledge_documents" x
    where t."document_id" = x."id"
      and t."embedding" is not null
      and (invalidate_knowledge_embeddings.tenant is null or x."tenant_id" = invalidate_knowledge_embeddings.tenant)
      and (
        (invalidate_knowledge_embeddings.source_model is not null and coalesce(t."embedding_model", x."embedding_model") = invalidate_knowledge_embeddings.source_model)
        or (invalidate_knowledge_embeddings.source_model is null and (invalidate_knowledge_embeddings.target_model is null or coalesce(t."embedding_model", x."embedding_model") is distinct from invalidate_knowledge_embeddings.target_model))
      )
    returning t."document_id" as document_id
  ),
  affected as (
    select distinct document_id from cleared
  ),
  updated as (
    update "better_supabase"."knowledge_documents" x set
      "status" = 'pending',
      "embedding_model" = invalidate_knowledge_embeddings.target_model,
      "updated_at" = now()
    from affected a
    where x."id" = a.document_id
    returning x."id" as id
  )
  select array(select id from updated), (select count(*)::integer from cleared)
  into v_ids, v_chunks;
  v_documents := coalesce(cardinality(v_ids), 0);
  return jsonb_build_object('documents', v_documents, 'chunks', v_chunks);
end;
$$;
revoke execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) to service_role;
-- When a document was last reviewed, by whom, and how often it should be.
create table "better_supabase"."knowledge_document_reviews" (
  "document_id" uuid primary key references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "tenant_id" uuid,
  "reviewed_at" timestamptz,
  "reviewed_by" uuid references auth.users (id) on delete set null,
  "review_every_days" integer constraint bsb_knowledge_document_reviews_review_every_days_check check ("review_every_days" >= 1 and "review_every_days" <= 3650),
  "created_at" timestamptz not null default now()
);
create index "knowledge_document_reviews_tenant_idx" on "better_supabase"."knowledge_document_reviews" ("tenant_id");
create index "knowledge_document_reviews_reviewed_by_idx" on "better_supabase"."knowledge_document_reviews" ("reviewed_by") where "reviewed_by" is not null;
alter table "better_supabase"."knowledge_document_reviews" enable row level security;
revoke all on "better_supabase"."knowledge_document_reviews" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_document_reviews" to authenticated;
grant all on "better_supabase"."knowledge_document_reviews" to service_role;
create policy bsb_knowledge_document_reviews_read on "better_supabase"."knowledge_document_reviews"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"));

-- One vote per reader and document. A not helpful vote names a reason.
create table "better_supabase"."knowledge_feedback" (
  "document_id" uuid not null references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "tenant_id" uuid,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "helpful" boolean not null,
  "reason" text constraint bsb_knowledge_feedback_reason_check check ("reason" in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other')),
  "comment" text constraint bsb_knowledge_feedback_comment_check check (length("comment") <= 2000),
  "created_at" timestamptz not null default now(),
  primary key ("document_id", "user_id"),
  constraint bsb_knowledge_feedback_vote_check check ("helpful" or "reason" is not null)
);
create index "knowledge_feedback_tenant_idx" on "better_supabase"."knowledge_feedback" ("tenant_id");
create index "knowledge_feedback_user_idx" on "better_supabase"."knowledge_feedback" ("user_id");
alter table "better_supabase"."knowledge_feedback" enable row level security;
revoke all on "better_supabase"."knowledge_feedback" from public, anon, authenticated;
grant select, insert, update on "better_supabase"."knowledge_feedback" to authenticated;
grant all on "better_supabase"."knowledge_feedback" to service_role;
create policy bsb_knowledge_feedback_read on "better_supabase"."knowledge_feedback"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"));
create policy bsb_knowledge_feedback_insert on "better_supabase"."knowledge_feedback"
  for insert to authenticated
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));
create policy bsb_knowledge_feedback_update on "better_supabase"."knowledge_feedback"
  for update to authenticated
  using (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid())) and (select better_supabase.actor_may_write()))
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));

-- The signals the client scores a document on: its status and chunks, when it
-- was last reviewed and is next due, and the votes with their reasons. Runs as
-- the caller, so a document the caller cannot read is not found.
create or replace function "better_supabase"."knowledge_document_quality"(document_id uuid, default_days integer default 180)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select jsonb_build_object(
    'documentId', x."id",
    'title', x."title",
    'status', x."status",
    'chunkCount', x."chunk_count",
    'updatedAt', x."updated_at",
    'reviewedAt', rv."reviewed_at",
    'reviewEveryDays', coalesce(rv."review_every_days", knowledge_document_quality.default_days),
    'dueAt', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)),
    'stale', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)) < now(),
    'helpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and v."helpful"),
    'notHelpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and not v."helpful"),
    'reasons', coalesce((
      select jsonb_object_agg(g.reason, g.n)
      from (
        select v."reason" as reason, count(*) as n
        from "better_supabase"."knowledge_feedback" v
        where v."document_id" = x."id" and not v."helpful"
        group by v."reason"
      ) g
    ), '{}'::jsonb)
  )
  into v_result
  from "better_supabase"."knowledge_documents" x
  left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
  where x."id" = knowledge_document_quality.document_id;

  if v_result is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  return v_result;
end;
$$;
revoke execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) to authenticated, service_role;

-- The caller's documents of a tenant that are past their review date, oldest
-- first. A document without its own interval uses default_days.
create or replace function "better_supabase"."stale_knowledge_documents"(tenant uuid, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'documentId', s.id,
    'title', s.title,
    'reviewedAt', s.reviewed_at,
    'dueAt', s.due_at
  ) order by s.due_at, s.id), '[]'::jsonb)
  from (
    select x."id" as id, x."title" as title, rv."reviewed_at" as reviewed_at,
      coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", stale_knowledge_documents.default_days)) as due_at
    from "better_supabase"."knowledge_documents" x
    left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
    where x."tenant_id" = stale_knowledge_documents.tenant
  ) s
  where s.due_at < now();
$$;
revoke execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) to authenticated, service_role;

-- Marks a document reviewed now, and optionally sets how often it should be.
-- The owner, a manager of the tenant or the service role may review.
-- @bsb-human-only
create or replace function "better_supabase"."review_knowledge_document"(document_id uuid, every_days integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc record;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."owner_id" as owner
  into v_doc
  from "better_supabase"."knowledge_documents" x
  where x."id" = review_knowledge_document.document_id;

  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;

  if v_doc.id is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.read'), false))) then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.manage'), false))) then
    raise exception 'not allowed to review this knowledge document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  if review_knowledge_document.every_days is not null and review_knowledge_document.every_days not between 1 and 3650 then
    raise exception 'every_days is between 1 and 3650' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_document_reviews" ("document_id", "tenant_id", "reviewed_at", "reviewed_by", "review_every_days")
  values (v_doc.id, v_doc.tenant, now(), auth.uid(), review_knowledge_document.every_days)
  on conflict ("document_id") do update set
    "reviewed_at" = excluded."reviewed_at",
    "reviewed_by" = excluded."reviewed_by",
    "review_every_days" = coalesce(excluded."review_every_days", "better_supabase"."knowledge_document_reviews"."review_every_days");

  return "better_supabase"."knowledge_document_quality"(v_doc.id);
end;
$$;
revoke execute on function "better_supabase"."review_knowledge_document"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."review_knowledge_document"(uuid, integer) to authenticated, service_role;

-- Records the caller's vote on a document they can read, replacing an earlier
-- one. A not helpful vote needs a reason.
create or replace function "better_supabase"."rate_knowledge_document"(document_id uuid, helpful boolean, reason text default null, comment text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if auth.uid() is null then
    raise exception 'only a signed-in user can rate a document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  select x."tenant_id" into v_tenant
  from "better_supabase"."knowledge_documents" x
  where x."id" = rate_knowledge_document.document_id;

  if not found then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not rate_knowledge_document.helpful and rate_knowledge_document.reason is null then
    raise exception 'a not helpful vote needs a reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  if rate_knowledge_document.reason is not null and rate_knowledge_document.reason not in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other') then
    raise exception 'unknown reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_feedback" ("document_id", "tenant_id", "user_id", "helpful", "reason", "comment")
  values (
    rate_knowledge_document.document_id,
    v_tenant,
    auth.uid(),
    rate_knowledge_document.helpful,
    case when rate_knowledge_document.helpful then null else rate_knowledge_document.reason end,
    rate_knowledge_document.comment
  )
  on conflict ("document_id", "user_id") do update set
    "helpful" = excluded."helpful",
    "reason" = excluded."reason",
    "comment" = excluded."comment",
    "created_at" = now();

  return "better_supabase"."knowledge_document_quality"(rate_knowledge_document.document_id);
end;
$$;
revoke execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) from public, anon;
grant execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("tenant_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_document_reviews" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_document_reviews" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_document_reviews" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_document_reviews" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_feedback" as restrictive
  for insert to public
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_feedback" as restrictive
  for update to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()))
  )
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_collection_readable"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."knowledge_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."knowledge_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What knowledge declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_knowledge"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"knowledge","level":3,"operations":{"read":"knowledge.read","write":"knowledge.write","manage":"knowledge.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_knowledge"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_knowledge"() to service_role;

-- blocks.knowledge.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."knowledge_collection_readable"(collection_id uuid)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."knowledge_collection_readable"($1) $$;
revoke execute on function "api"."knowledge_collection_readable"(uuid) from public, anon;
grant execute on function "api"."knowledge_collection_readable"(uuid) to authenticated, service_role;

create or replace function "api"."create_knowledge_collection"(tenant uuid, name text, description text default null, visibility text default 'automatic', priority integer default 0, audience text default 'internal')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_knowledge_collection"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."create_knowledge_collection"(uuid, text, text, text, integer, text) from public, anon;
grant execute on function "api"."create_knowledge_collection"(uuid, text, text, text, integer, text) to authenticated, service_role;

create or replace function "api"."update_knowledge_collection"(collection_id uuid, patch jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_knowledge_collection"($1, $2) $$;
revoke execute on function "api"."update_knowledge_collection"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_knowledge_collection"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."delete_knowledge_collection"(collection_id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_knowledge_collection"($1) $$;
revoke execute on function "api"."delete_knowledge_collection"(uuid) from public, anon;
grant execute on function "api"."delete_knowledge_collection"(uuid) to authenticated, service_role;

create or replace function "api"."list_knowledge_collections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_knowledge_collections"($1) $$;
revoke execute on function "api"."list_knowledge_collections"(uuid) from public, anon;
grant execute on function "api"."list_knowledge_collections"(uuid) to authenticated, service_role;

create or replace function "api"."page_knowledge_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_knowledge_collections"($1, $2) $$;
revoke execute on function "api"."page_knowledge_collections"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_knowledge_collections"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_knowledge_collection"(collection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_knowledge_collection"($1) $$;
revoke execute on function "api"."get_knowledge_collection"(uuid) from public, anon;
grant execute on function "api"."get_knowledge_collection"(uuid) to authenticated, service_role;

create or replace function "api"."set_knowledge_collection_grant"(collection_id uuid, user_id uuid default null, team_id text default null, granted boolean default true)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_knowledge_collection_grant"($1, $2, $3, $4) $$;
revoke execute on function "api"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) from public, anon;
grant execute on function "api"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) to authenticated, service_role;

create or replace function "api"."list_knowledge_collection_grants"(collection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_knowledge_collection_grants"($1) $$;
revoke execute on function "api"."list_knowledge_collection_grants"(uuid) from public, anon;
grant execute on function "api"."list_knowledge_collection_grants"(uuid) to authenticated, service_role;

create or replace function "api"."create_knowledge_document"(tenant uuid, title text, scope text default 'user', scope_id uuid default null, file_id uuid default null, source text default null, metadata jsonb default '{}', owner uuid default null, collection_id uuid default null, subject_type text default null, subject_id text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_knowledge_document"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11) $$;
revoke execute on function "api"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) from public, anon;
grant execute on function "api"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) to authenticated, service_role;

create or replace function "api"."write_knowledge_chunks"(document_id uuid, chunks jsonb, model text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."write_knowledge_chunks"($1, $2, $3) $$;
revoke execute on function "api"."write_knowledge_chunks"(uuid, jsonb, text) from public, anon;
grant execute on function "api"."write_knowledge_chunks"(uuid, jsonb, text) to authenticated, service_role;

create or replace function "api"."get_knowledge_document"(document_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_knowledge_document"($1) $$;
revoke execute on function "api"."get_knowledge_document"(uuid) from public, anon;
grant execute on function "api"."get_knowledge_document"(uuid) to authenticated, service_role;

create or replace function "api"."list_knowledge_documents"(tenant uuid, scope text default null, scope_id uuid default null, max_rows integer default 100, collection_id uuid default null, subject_type text default null, subject_id text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_knowledge_documents"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) from public, anon;
grant execute on function "api"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) to authenticated, service_role;

create or replace function "api"."page_knowledge_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_knowledge_documents"($1, $2) $$;
revoke execute on function "api"."page_knowledge_documents"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_knowledge_documents"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."delete_knowledge_document"(document_id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_knowledge_document"($1) $$;
revoke execute on function "api"."delete_knowledge_document"(uuid) from public, anon;
grant execute on function "api"."delete_knowledge_document"(uuid) to authenticated, service_role;

create or replace function "api"."knowledge_search"(tenant uuid, query_embedding extensions.vector default null, query_text text default null, scopes jsonb default null, k integer default 8, filter jsonb default null, collections uuid[] default null, priority_order boolean default true, model text default null, ef_search integer default null, audiences text[] default null, min_similarity double precision default null, neighbours integer default 0, text_weight double precision default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."knowledge_search"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14) $$;
revoke execute on function "api"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) from public, anon;
grant execute on function "api"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) to authenticated, service_role;

create or replace function "api"."probe_knowledge_recall"(tenant uuid default null, sample integer default 50, k integer default 8, ef_search integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."probe_knowledge_recall"($1, $2, $3, $4) $$;
revoke execute on function "api"."probe_knowledge_recall"(uuid, integer, integer, integer) from public, anon, authenticated;
grant execute on function "api"."probe_knowledge_recall"(uuid, integer, integer, integer) to service_role;

create or replace function "api"."pending_knowledge_chunks"(document_id uuid, batch integer default 64)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."pending_knowledge_chunks"($1, $2) $$;
revoke execute on function "api"."pending_knowledge_chunks"(uuid, integer) from public, anon, authenticated;
grant execute on function "api"."pending_knowledge_chunks"(uuid, integer) to service_role;

create or replace function "api"."set_knowledge_embeddings"(document_id uuid, embeddings jsonb, model text default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_knowledge_embeddings"($1, $2, $3) $$;
revoke execute on function "api"."set_knowledge_embeddings"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "api"."set_knowledge_embeddings"(uuid, jsonb, text) to service_role;

create or replace function "api"."fail_knowledge_document"(document_id uuid, error text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fail_knowledge_document"($1, $2) $$;
revoke execute on function "api"."fail_knowledge_document"(uuid, text) from public, anon, authenticated;
grant execute on function "api"."fail_knowledge_document"(uuid, text) to service_role;

create or replace function "api"."pending_knowledge_documents"(batch integer default 10)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."pending_knowledge_documents"($1) $$;
revoke execute on function "api"."pending_knowledge_documents"(integer) from public, anon, authenticated;
grant execute on function "api"."pending_knowledge_documents"(integer) to service_role;

create or replace function "api"."reembed_knowledge"(tenant uuid default null, model text default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reembed_knowledge"($1, $2) $$;
revoke execute on function "api"."reembed_knowledge"(uuid, text) from public, anon, authenticated;
grant execute on function "api"."reembed_knowledge"(uuid, text) to service_role;

create or replace function "api"."count_knowledge_embedded_by_model"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."count_knowledge_embedded_by_model"($1) $$;
revoke execute on function "api"."count_knowledge_embedded_by_model"(uuid) from public, anon, authenticated;
grant execute on function "api"."count_knowledge_embedded_by_model"(uuid) to service_role;

create or replace function "api"."invalidate_knowledge_embeddings"(tenant uuid default null, source_model text default null, target_model text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."invalidate_knowledge_embeddings"($1, $2, $3) $$;
revoke execute on function "api"."invalidate_knowledge_embeddings"(uuid, text, text) from public, anon, authenticated;
grant execute on function "api"."invalidate_knowledge_embeddings"(uuid, text, text) to service_role;

create or replace function "api"."knowledge_document_quality"(document_id uuid, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."knowledge_document_quality"($1, $2) $$;
revoke execute on function "api"."knowledge_document_quality"(uuid, integer) from public, anon;
grant execute on function "api"."knowledge_document_quality"(uuid, integer) to authenticated, service_role;

create or replace function "api"."stale_knowledge_documents"(tenant uuid, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."stale_knowledge_documents"($1, $2) $$;
revoke execute on function "api"."stale_knowledge_documents"(uuid, integer) from public, anon;
grant execute on function "api"."stale_knowledge_documents"(uuid, integer) to authenticated, service_role;

create or replace function "api"."review_knowledge_document"(document_id uuid, every_days integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."review_knowledge_document"($1, $2) $$;
revoke execute on function "api"."review_knowledge_document"(uuid, integer) from public, anon;
grant execute on function "api"."review_knowledge_document"(uuid, integer) to authenticated, service_role;

create or replace function "api"."rate_knowledge_document"(document_id uuid, helpful boolean, reason text default null, comment text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."rate_knowledge_document"($1, $2, $3, $4) $$;
revoke execute on function "api"."rate_knowledge_document"(uuid, boolean, text, text) from public, anon;
grant execute on function "api"."rate_knowledge_document"(uuid, boolean, text, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block-data knowledge
-- @bsb-hash sha256:d9171447297f9e6ed108a4d70cedd38a4799e0559afcbd52a1956c99df13dd84
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block knowledge@11 managed
-- @bsb-hash sha256:1f35d911cd22f787b5701526036c47b82da89a75696d64730e250146464f5ebe
-- Documents and chunks for retrieval with an embedding and a tsvector each, scoped to an organization, agent, project, chat, user or record (subject) and grouped into collections with a visibility, a priority and grants, plus system documents shared with every tenant; hybrid search with reciprocal rank fusion, chunks that keep their embedding when unchanged, and an embed job per document when jobs is installed. With ai-files and jobs, queue_knowledge_file ingests a file through a job.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Collections group documents. automatic ones show up in every search of
-- their tenant, restricted ones only for their grants and admins, disabled
-- ones in no search. A collection without a tenant is a system collection.
-- audience says who its documents may be quoted to: a search names the
-- audiences it answers for and reads no other collection.
-- better_supabase.knowledge_collections is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."knowledge_collections" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."knowledge_collections" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."knowledge_collections" add column if not exists "name" text constraint bsb_knowledge_collections_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."knowledge_collections" add column if not exists "description" text;
alter table "better_supabase"."knowledge_collections" add column if not exists "visibility" text not null default 'automatic' constraint bsb_knowledge_collections_visibility_check check ("visibility" in ('automatic', 'restricted', 'disabled'));
alter table "better_supabase"."knowledge_collections" add column if not exists "audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check check ("audience" ~ '^[a-z0-9][a-z0-9_-]{0,49}$');
alter table "better_supabase"."knowledge_collections" add column if not exists "priority" integer not null default 0;
alter table "better_supabase"."knowledge_collections" add column if not exists "created_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."knowledge_collections" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."knowledge_collections" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "knowledge_collections_id_idx" on "better_supabase"."knowledge_collections" ("id");
create unique index if not exists knowledge_collections_name_key on "better_supabase"."knowledge_collections" ("tenant_id", "name") nulls not distinct;
create index if not exists knowledge_collections_created_by_idx on "better_supabase"."knowledge_collections" ("created_by");
alter table "better_supabase"."knowledge_collections" enable row level security;
grant select on "better_supabase"."knowledge_collections" to authenticated;
grant all on "better_supabase"."knowledge_collections" to service_role;

-- better_supabase.knowledge_collection_grants is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."knowledge_collection_grants" add column if not exists "collection_id" uuid references "better_supabase"."knowledge_collections" ("id") on delete cascade;
alter table "better_supabase"."knowledge_collection_grants" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."knowledge_collection_grants" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."knowledge_collection_grants" add column if not exists "team_id" text;
alter table "better_supabase"."knowledge_collection_grants" add column if not exists "created_at" timestamptz not null default now();
create unique index if not exists knowledge_collection_grants_key on "better_supabase"."knowledge_collection_grants" ("collection_id", "user_id", "team_id") nulls not distinct;
create index if not exists knowledge_collection_grants_user_idx on "better_supabase"."knowledge_collection_grants" ("user_id") where "user_id" is not null;
create index if not exists knowledge_collection_grants_tenant_idx on "better_supabase"."knowledge_collection_grants" ("tenant_id") where "tenant_id" is not null;
alter table "better_supabase"."knowledge_collection_grants" enable row level security;
grant all on "better_supabase"."knowledge_collection_grants" to service_role;

-- Security definer, so the documents policy can check grants the caller
-- can't select.
create or replace function "better_supabase"."knowledge_collection_readable"(collection_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."knowledge_collections" c
    where c."id" = knowledge_collection_readable.collection_id
      and (c."tenant_id" is null or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.read'), false))
      and (c."visibility"::text = 'automatic'
        or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (c."tenant_id" is not null and coalesce(better_supabase.can('tenant', c."tenant_id", 'knowledge.manage'), false)))
        or exists (
          select 1 from "better_supabase"."knowledge_collection_grants" x
          where x."collection_id" = c."id" and (x."user_id" = auth.uid())
        ))
  )
$$;
revoke execute on function "better_supabase"."knowledge_collection_readable"(uuid) from public, anon;
grant execute on function "better_supabase"."knowledge_collection_readable"(uuid) to authenticated, service_role;
create policy bsb_knowledge_collections_select on "better_supabase"."knowledge_collections"
  for select to authenticated
  using ("better_supabase"."knowledge_collection_readable"("id"));

-- Creates a collection. A tenant's admins create its collections; only the
-- service role creates a system collection (tenant null).

create or replace function "better_supabase"."create_knowledge_collection"(
  tenant uuid,
  name text,
  description text default null,
  visibility text default 'automatic',
  priority integer default 0,
  audience text default 'internal'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_knowledge_collection.tenant is not null and coalesce(better_supabase.can('tenant', create_knowledge_collection.tenant, 'knowledge.manage'), false))) then
    raise exception 'only admins add knowledge collections' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_collection.visibility is null or create_knowledge_collection.visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', create_knowledge_collection.visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  if create_knowledge_collection.audience is null or create_knowledge_collection.audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', create_knowledge_collection.audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  insert into "better_supabase"."knowledge_collections" ("tenant_id", "name", "description", "visibility", "audience", "priority", "created_by")
  values (create_knowledge_collection.tenant, create_knowledge_collection.name, create_knowledge_collection.description, better_supabase.as_column_type(create_knowledge_collection.visibility, (null::"better_supabase"."knowledge_collections")."visibility"), better_supabase.as_column_type(create_knowledge_collection.audience, (null::"better_supabase"."knowledge_collections")."audience"), coalesce(create_knowledge_collection.priority, 0), auth.uid())
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility"::text, 'audience', v_row."audience"::text, 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) to authenticated, service_role;

-- Changes the name, description, visibility, audience or priority a patch names.
create or replace function "better_supabase"."update_knowledge_collection"(collection_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_visibility text := coalesce(update_knowledge_collection.patch ->> 'visibility', 'automatic');
  v_audience text := update_knowledge_collection.patch ->> 'audience';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = update_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', update_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if update_knowledge_collection.patch ? 'visibility' then
  if v_visibility is null or v_visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', v_visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  end if;
  if update_knowledge_collection.patch ? 'audience' then
  if v_audience is null or v_audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', v_audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  end if;
  update "better_supabase"."knowledge_collections" x set
    "name" = coalesce(update_knowledge_collection.patch ->> 'name', x."name"),
    "description" = case when update_knowledge_collection.patch ? 'description' then update_knowledge_collection.patch ->> 'description' else x."description" end,
    "visibility" = case when update_knowledge_collection.patch ? 'visibility' then better_supabase.as_column_type(v_visibility, (null::"better_supabase"."knowledge_collections")."visibility") else x."visibility" end,
    "audience" = case when update_knowledge_collection.patch ? 'audience' then better_supabase.as_column_type(v_audience, (null::"better_supabase"."knowledge_collections")."audience") else x."audience" end,
    "priority" = coalesce((update_knowledge_collection.patch ->> 'priority')::integer, x."priority"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility"::text, 'audience', v_row."audience"::text, 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) to authenticated, service_role;

-- Deletes a collection; its documents stay, without a collection.
create or replace function "better_supabase"."delete_knowledge_collection"(collection_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = delete_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', delete_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  delete from "better_supabase"."knowledge_collections" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_collection"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant, system ones included,
-- highest priority first.
create or replace function "better_supabase"."list_knowledge_collections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."priority" desc, x."name"), '[]')
  from "better_supabase"."knowledge_collections" x
  where x."tenant_id" = list_knowledge_collections.tenant or x."tenant_id" is null
$$;
revoke execute on function "better_supabase"."list_knowledge_collections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collections"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant as a keyset page (ADR 1077),
-- system ones included, highest priority first. filters is { visibility (a
-- value or a list), search (name, description), sort (priority, name,
-- createdAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. audience filters like visibility.
create or replace function "better_supabase"."page_knowledge_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_collections.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility', 'audience') then
      raise exception 'facet is one of visibility, audience' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility"::text)::text when 'audience' then (x."audience"::text)::text end) as v
      from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('priority', 'name', 'createdAt') then
    raise exception 'sort is one of priority, name, createdAt' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."tenant_id" = page_knowledge_collections.tenant or x."tenant_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or x."visibility"::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or x."audience"::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller can read, or null.
create or replace function "better_supabase"."get_knowledge_collection"(collection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility"::text, 'audience', x."audience"::text, 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_collections" x where x."id" = get_knowledge_collection.collection_id
$$;
revoke execute on function "better_supabase"."get_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_collection"(uuid) to authenticated, service_role;

-- Grants a user or a team a restricted collection, or revokes it. Returns
-- whether anything changed. The grant keeps the collection's tenant.
create or replace function "better_supabase"."set_knowledge_collection_grant"(collection_id uuid, user_id uuid default null, team_id text default null, granted boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = set_knowledge_collection_grant.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', set_knowledge_collection_grant.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if (set_knowledge_collection_grant.user_id is null) = (set_knowledge_collection_grant.team_id is null) then
    raise exception 'name a user or a team' using errcode = '22023', hint = 'KNOWLEDGE_GRANT';
  end if;
  if set_knowledge_collection_grant.granted then
    insert into "better_supabase"."knowledge_collection_grants" ("collection_id", "tenant_id", "user_id", "team_id")
    values (v_row."id", v_row."tenant_id", set_knowledge_collection_grant.user_id, set_knowledge_collection_grant.team_id)
    on conflict do nothing;
  else
    delete from "better_supabase"."knowledge_collection_grants" x
    where x."collection_id" = v_row."id"
      and x."user_id" is not distinct from set_knowledge_collection_grant.user_id
      and x."team_id" is not distinct from set_knowledge_collection_grant.team_id;
  end if;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) to authenticated, service_role;

-- The grants of a collection, for its admins.
create or replace function "better_supabase"."list_knowledge_collection_grants"(collection_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = list_knowledge_collection_grants.collection_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', list_knowledge_collection_grants.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('user_id', x."user_id", 'team_id', x."team_id", 'created_at', x."created_at") order by x."created_at"), '[]')
    from "better_supabase"."knowledge_collection_grants" x where x."collection_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) to authenticated, service_role;

-- Documents for retrieval: uploaded files, pasted text and synced rows, split
-- into chunks with an embedding and a tsvector each. The app chunks and
-- embeds; the database stores, scopes and searches.
-- better_supabase.knowledge_documents is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."knowledge_documents" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."knowledge_documents" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."knowledge_documents" add column if not exists "owner_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."knowledge_documents" add column if not exists "scope" text not null default 'user' constraint bsb_knowledge_documents_scope_check check ("scope" in ('organization', 'agent', 'project', 'chat', 'user'));
alter table "better_supabase"."knowledge_documents" add column if not exists "scope_id" uuid;
alter table "better_supabase"."knowledge_documents" add column if not exists "file_id" uuid;
alter table "better_supabase"."knowledge_documents" add column if not exists "title" text constraint bsb_knowledge_documents_title_check check (length("title") >= 1 and length("title") <= 500);
alter table "better_supabase"."knowledge_documents" add column if not exists "source" text;
alter table "better_supabase"."knowledge_documents" add column if not exists "metadata" jsonb not null default '{}' constraint bsb_knowledge_documents_metadata_check check (jsonb_typeof("metadata") = 'object');
alter table "better_supabase"."knowledge_documents" add column if not exists "status" text not null default 'pending' constraint bsb_knowledge_documents_status_check check ("status" in ('pending', 'ready', 'failed'));
alter table "better_supabase"."knowledge_documents" add column if not exists "error" text;
alter table "better_supabase"."knowledge_documents" add column if not exists "chunk_count" integer not null default 0;
alter table "better_supabase"."knowledge_documents" add column if not exists "embedding_model" text;
alter table "better_supabase"."knowledge_documents" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."knowledge_documents" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "knowledge_documents_id_idx" on "better_supabase"."knowledge_documents" ("id");
create index if not exists knowledge_documents_tenant_idx on "better_supabase"."knowledge_documents" ("tenant_id", "scope", "scope_id");
create index if not exists knowledge_documents_owner_idx on "better_supabase"."knowledge_documents" ("owner_id") where "owner_id" is not null;
create index if not exists knowledge_documents_collection_idx on "better_supabase"."knowledge_documents" ("collection_id") where "collection_id" is not null;
create index if not exists knowledge_documents_file_idx on "better_supabase"."knowledge_documents" ("file_id") where "file_id" is not null;
create index if not exists knowledge_documents_pending_idx on "better_supabase"."knowledge_documents" ("updated_at") where "status" = 'pending';
alter table "better_supabase"."knowledge_documents" enable row level security;
grant select on "better_supabase"."knowledge_documents" to authenticated;
grant all on "better_supabase"."knowledge_documents" to service_role;
create policy bsb_knowledge_documents_select on "better_supabase"."knowledge_documents"
  for select to authenticated
  using (("tenant_id" is null or case when "scope"::text = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")));

-- A chunk is visible when its document is, so search inherits the scopes.
-- context is a prefix that places the chunk in its document (a title, a
-- heading path, a sentence a model wrote): the embedding and the full-text
-- index cover it with the content, and a hit returns it apart. language is the
-- text search configuration of the chunk, one of options.languages.
-- better_supabase.knowledge_chunks is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."knowledge_chunks" add column if not exists "document_id" uuid references "better_supabase"."knowledge_documents" ("id") on delete cascade;
alter table "better_supabase"."knowledge_chunks" add column if not exists "idx" integer constraint bsb_knowledge_chunks_idx_check check ("idx" >= 0);
alter table "better_supabase"."knowledge_chunks" add column if not exists "content" text constraint bsb_knowledge_chunks_content_check check (length("content") > 0);
alter table "better_supabase"."knowledge_chunks" add column if not exists "context" text constraint bsb_knowledge_chunks_context_check check (length("context") <= 4000);
alter table "better_supabase"."knowledge_chunks" add column if not exists "language" text not null default 'simple' constraint bsb_knowledge_chunks_language_check check ("language" in ('simple'));
alter table "better_supabase"."knowledge_chunks" add column if not exists "token_count" integer;
alter table "better_supabase"."knowledge_chunks" add column if not exists "embedding" extensions.vector(1536);
alter table "better_supabase"."knowledge_chunks" add column if not exists "embedding_model" text;
alter table "better_supabase"."knowledge_chunks" add column if not exists "embedding_hash" text;
alter table "better_supabase"."knowledge_chunks" add column if not exists "metadata" jsonb not null default '{}';
alter table "better_supabase"."knowledge_chunks" add column if not exists "tsv" tsvector generated always as (to_tsvector('simple'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end)) stored;
create unique index if not exists "bsb_knowledge_chunks_index_key" on "better_supabase"."knowledge_chunks" ("document_id", "idx");
create index if not exists knowledge_chunks_embedding_idx on "better_supabase"."knowledge_chunks" using hnsw ("embedding" extensions.vector_cosine_ops);
create index if not exists knowledge_chunks_tsv_idx on "better_supabase"."knowledge_chunks" using gin ("tsv");
create index if not exists knowledge_chunks_pending_idx on "better_supabase"."knowledge_chunks" ("document_id", "idx") where "embedding" is null;
alter table "better_supabase"."knowledge_chunks" enable row level security;
grant select on "better_supabase"."knowledge_chunks" to authenticated;
grant all on "better_supabase"."knowledge_chunks" to service_role;
create policy bsb_knowledge_chunks_select on "better_supabase"."knowledge_chunks"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "document_id"));

-- Creates a document for the caller (or for owner, as the service role).
-- Organization and agent knowledge needs the manage permission. Only the
-- service role creates a system document (tenant null, organization scope).
-- A document joins a collection of its tenant, or a system collection.
-- Subject knowledge names a record (subject_type, subject_id) of the tenant
-- that the caller can read, and is read only by those who can read it.

create or replace function "better_supabase"."create_knowledge_document"(
  tenant uuid,
  title text,
  scope text default 'user',
  scope_id uuid default null,
  file_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then create_knowledge_document.owner else auth.uid() end;
  v_scope_id uuid := create_knowledge_document.scope_id;
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and (auth.uid() is null or create_knowledge_document.tenant is null or not coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.write'), false)) then
    raise exception 'you may not add knowledge here' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.tenant is null then
    v_owner := null;
  end if;
  if create_knowledge_document.collection_id is not null and not exists (
    select 1 from "better_supabase"."knowledge_collections" kc
    where kc."id" = create_knowledge_document.collection_id
      and (kc."tenant_id" is null or kc."tenant_id" = create_knowledge_document.tenant)
      and "better_supabase"."knowledge_collection_readable"(kc."id")
  ) then
    raise exception 'collection % not found', create_knowledge_document.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if create_knowledge_document.scope in ('organization', 'agent') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.manage'), false)) then
    raise exception 'only admins add % knowledge', create_knowledge_document.scope using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.scope = 'user' then
    v_scope_id := coalesce(v_scope_id, v_owner);
    if v_scope_id is null or v_scope_id is distinct from v_owner then
      raise exception 'user knowledge belongs to its owner' using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
    end if;
  end if;
  if create_knowledge_document.scope is null
    or create_knowledge_document.scope not in ('organization', 'agent', 'project', 'chat', 'user')
    or (create_knowledge_document.scope in ('organization', 'subject')) <> (v_scope_id is null) then
    raise exception '% knowledge needs %', create_knowledge_document.scope, case when create_knowledge_document.scope in ('organization', 'subject') then 'no scope_id' else 'a scope_id' end using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
  end if;
  if (create_knowledge_document.scope = 'subject') <> (create_knowledge_document.subject_type is not null and create_knowledge_document.subject_id is not null)
    or (create_knowledge_document.scope <> 'subject' and (create_knowledge_document.subject_type is not null or create_knowledge_document.subject_id is not null)) then
    raise exception 'subject knowledge needs subject_type and subject_id, and other scopes neither' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if create_knowledge_document.scope = 'chat' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or false) then
    raise exception 'chat % not found', v_scope_id using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "better_supabase"."knowledge_documents" ("tenant_id", "owner_id", "scope", "scope_id", "file_id", "title", "collection_id", "source", "metadata", "subject_type", "subject_id")
  values (create_knowledge_document.tenant, v_owner, better_supabase.as_column_type(create_knowledge_document.scope, (null::"better_supabase"."knowledge_documents")."scope"), v_scope_id, create_knowledge_document.file_id, create_knowledge_document.title, create_knowledge_document.collection_id, create_knowledge_document.source, coalesce(create_knowledge_document.metadata, '{}'), create_knowledge_document.subject_type, create_knowledge_document.subject_id)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) to authenticated, service_role;

-- Replaces a document's chunks. A chunk whose text is unchanged keeps its
-- embedding unless the model changed; the rest wait for the embed job.
-- chunks is a list of {content, context, language, tokens, metadata}, or
-- {"items": list}. A chunk whose context changed is embedded again, since its
-- vector covers the context.
create or replace function "better_supabase"."write_knowledge_chunks"(document_id uuid, chunks jsonb, model text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
  v_count integer;
  v_keep boolean;
  v_items jsonb := case when jsonb_typeof(write_knowledge_chunks.chunks) = 'object' then write_knowledge_chunks.chunks -> 'items' else write_knowledge_chunks.chunks end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = write_knowledge_chunks.document_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    raise exception 'document % not found', document_id using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;
  if coalesce(jsonb_typeof(v_items), '') <> 'array' or jsonb_array_length(v_items) > 10000 then
    raise exception 'chunks must be an array of at most 10000 chunks' using errcode = '22023', hint = 'KNOWLEDGE_CHUNKS';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_items) e
    where e.value ->> 'language' is not null and e.value ->> 'language' not in ('simple')
  ) then
    raise exception 'a chunk names a language outside options.languages' using errcode = '22023', hint = 'KNOWLEDGE_LANGUAGE';
  end if;
  v_count := jsonb_array_length(v_items);
  v_keep := write_knowledge_chunks.model is not distinct from v_row."embedding_model" or write_knowledge_chunks.model is null;
  insert into "better_supabase"."knowledge_chunks" as t ("document_id", "idx", "content", "context", "language", "token_count", "metadata")
  select v_row."id", (e.ord - 1)::integer, e.value ->> 'content', nullif(e.value ->> 'context', ''), better_supabase.as_column_type(coalesce(e.value ->> 'language', 'simple'), (null::"better_supabase"."knowledge_chunks")."language"), (e.value ->> 'tokens')::integer, coalesce(e.value -> 'metadata', '{}')
  from jsonb_array_elements(v_items) with ordinality e(value, ord)
  on conflict ("document_id", "idx") do update set
    "content" = excluded."content",
    "context" = excluded."context",
    "language" = excluded."language",
    "token_count" = excluded."token_count",
    "metadata" = excluded."metadata",
    "embedding" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding" end,
    "embedding_model" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_model" end,
    "embedding_hash" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_hash" end;
  delete from "better_supabase"."knowledge_chunks" x where x."document_id" = v_row."id" and x."idx" >= v_count;
  update "better_supabase"."knowledge_documents" x set
    "status" = better_supabase.as_column_type(case when exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is null) then 'pending' else 'ready' end, (null::"better_supabase"."knowledge_documents")."status"),
    "error" = null,
    "chunk_count" = v_count,
    "embedding_model" = coalesce(write_knowledge_chunks.model, x."embedding_model"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'pending' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) to authenticated, service_role;

create or replace function "better_supabase"."get_knowledge_document"(document_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_documents" x where x."id" = get_knowledge_document.document_id
$$;
revoke execute on function "better_supabase"."get_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_document"(uuid) to authenticated, service_role;

-- The documents the caller can read in a tenant, newest first. With a
-- collection, its documents, system ones included. With a record, the
-- subject knowledge about it.

create or replace function "better_supabase"."list_knowledge_documents"(
  tenant uuid,
  scope text default null,
  scope_id uuid default null,
  max_rows integer default 100,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."created_at" desc), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y
    where (y."tenant_id" = list_knowledge_documents.tenant or (y."tenant_id" is null and list_knowledge_documents.collection_id is not null))
      and (list_knowledge_documents.collection_id is null or y."collection_id" = list_knowledge_documents.collection_id)
      and (list_knowledge_documents.scope is null or y."scope"::text = list_knowledge_documents.scope)
      and (list_knowledge_documents.scope_id is null or y."scope_id" = list_knowledge_documents.scope_id)
      and (list_knowledge_documents.subject_type is null or y."subject_type" = list_knowledge_documents.subject_type)
      and (list_knowledge_documents.subject_id is null or y."subject_id" = list_knowledge_documents.subject_id)
    order by y."created_at" desc
    limit least(greatest(list_knowledge_documents.max_rows, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) to authenticated, service_role;

-- The documents the caller can read in a tenant as a keyset page (ADR 1077).
-- filters is { collectionId (one uuid), scopeId (one uuid), subjectType, subjectId,
-- scope (a value or a list), status (a value or a list), search (title), sort
-- (createdAt, title), direction, facet, count, limit, after, paged,
-- total, totalCap }. With a collection, its documents, system ones included.
create or replace function "better_supabase"."page_knowledge_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_collection text := nullif(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters #>> '{collectionId,0}' else v_filters ->> 'collectionId' end, '');
  v_scope_id text := nullif(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters #>> '{scopeId,0}' else v_filters ->> 'scopeId' end, '');
  v_subject_type text := nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '');
  v_subject_id text := nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '');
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
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters -> 'collectionId' when jsonb_typeof(v_filters -> 'collectionId') in ('string', 'number') then jsonb_build_array(v_filters -> 'collectionId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') or exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters -> 'scopeId' when jsonb_typeof(v_filters -> 'scopeId') in ('string', 'number') then jsonb_build_array(v_filters -> 'scopeId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'collectionId and scopeId are uuids' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('scope', 'status') then
      raise exception 'facet is one of scope, status' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'scope' then (x."scope"::text)::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'title') then
    raise exception 'sort is one of createdAt, title' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."tenant_id" = page_knowledge_documents.tenant or (x."tenant_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or x."scope"::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_knowledge_document"(document_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = delete_knowledge_document.document_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'knowledge.manage'), false)) then
    return false;
  end if;
  delete from "better_supabase"."knowledge_documents" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_document"(uuid) to authenticated, service_role;

-- Hybrid search over the chunks the caller can read: the vector and the
-- full-text rankings fused with reciprocal rank fusion (k = 60), or their
-- scores with text_weight. Up to
-- 10000 searched chunks are all compared. More go through the index, whose
-- iterative scan gives up after hnsw.max_scan_tuples rows of every tenant, so
-- they are compared as well when it finds too few. scopes is a
-- list of {"scope", "id"} objects ({"scope": "subject", "type", "id"} for a
-- record), or {"items": list}; null searches every scope. collections limits it to those collections. System documents count
-- in every tenant, disabled collections in none, and a collection with a
-- higher priority ranks its chunks first, or ranks them by score alone when
-- priority_order is false.
-- audiences names who the answer is for. Only collections with one of those
-- audiences are read, and a document outside any collection counts as
-- 'internal'. The filter holds for every caller, the service role
-- included, and a search that names no audience fails with
-- KNOWLEDGE_AUDIENCE_REQUIRED.
-- The text half matches a chunk that holds any term of the query, in the
-- chunk's own language, and ranks by cover density. With a query embedding a
-- text hit needs at least half of the terms. Stop words of every configured
-- language are dropped from the query first.
-- Returns a JSON array of {document_id, idx, chunk_id, organization_id,
-- collection_id, content, context, language, metadata, title, source, score,
-- similarity}; chunk_id is the document id and idx joined by '#', and organization_id is null for a
-- system document. similarity is the cosine similarity to the query
-- embedding, or null when the chunk has no vector of the query's model; a hit
-- whose similarity is known and below min_similarity is dropped. neighbours
-- adds to each hit the chunks up to that many places before and after it in
-- its document, as {idx, chunk_id, content}, at most 5 each way.
-- text_weight fuses scores instead of ranks when the search has a query
-- embedding: score is the similarity plus text_weight (0 to 1) times the share
-- of the query's terms the chunk holds. Rank fusion lets the best text hit
-- pass a closer vector hit; score fusion keeps the vector order unless the
-- text difference outweighs the similarity difference.
-- The custom plan setting lets the planner fold the null
-- collections parameter, so the collection filter can use its index. A
-- query embedding needs the model that made it: only chunks of documents
-- embedded by that model are compared, since vectors of two models live in
-- different spaces. ef_search sets hnsw.ef_search for this call: a higher value
-- finds more of the true neighbours and takes longer.

create or replace function "better_supabase"."knowledge_search"(
  tenant uuid,
  query_embedding extensions.vector default null,
  query_text text default null,
  scopes jsonb default null,
  k integer default 8,
  filter jsonb default null,
  collections uuid[] default null,
  priority_order boolean default true,
  model text default null,
  ef_search integer default null,
  audiences text[] default null,
  min_similarity double precision default null,
  neighbours integer default 0,
  text_weight double precision default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
set plan_cache_mode = force_custom_plan
as $$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_neighbours integer := least(greatest(coalesce(knowledge_search.neighbours, 0), 0), 5);
  v_text_weight double precision := case when knowledge_search.query_embedding is not null and knowledge_search.text_weight is not null then least(greatest(knowledge_search.text_weight, 0), 1) end;
  v_rows jsonb;
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if coalesce(cardinality(knowledge_search.audiences), 0) = 0 then
    raise exception 'a knowledge search names the audiences it answers for' using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE_REQUIRED';
  end if;
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(knowledge_search.ef_search, 1), 1000)::text, true);
  end if;
  with docs as materialized (
    select x."id" as id, x."tenant_id" as doc_tenant, x."title" as title, x."source" as source, x."collection_id" as collection_id, x."embedding_model" as model, x."chunk_count" as chunks, coalesce((select kc."priority" from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id"), 0) as priority from "better_supabase"."knowledge_documents" x
    where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility"::text <> 'disabled' and kc."audience"::text = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"::text
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter)
  ),
  index_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
    from "better_supabase"."knowledge_chunks" t
    where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility"::text <> 'disabled' and kc."audience"::text = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"::text
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter) and x."embedding_model" = knowledge_search.model)
      and (select coalesce(sum(docs.chunks), 0) from docs where docs.model = knowledge_search.model) > 10000
    order by t."embedding" operator(extensions.<=>) knowledge_search.query_embedding
    limit v_candidates
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= v_candidates
    union all
    select * from (
      select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
      from "better_supabase"."knowledge_chunks" t
      where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" = any(array(select docs.id from docs where docs.model = knowledge_search.model))
      order by (t."embedding" operator(extensions.<=>) knowledge_search.query_embedding) + 0
      limit v_candidates
    ) e where (select count(*) from index_hits) < v_candidates
  ),
  vector_ranked as (
    select h.document_id, h.idx, h.distance, row_number() over (order by h.distance, h.document_id, h.idx) as rank from vector_hits h
  ),
  terms as materialized (
    select w.term
    from unnest(tsvector_to_array(to_tsvector('simple'::regconfig, coalesce(knowledge_search.query_text, '')))) w(term)
    where w.term !~ '[''\\]'
      and length(to_tsvector('simple'::regconfig, w.term)) > 0
  ),
  queries as materialized (
    select l.language,
      to_tsquery(l.config, string_agg('''' || terms.term || '''', ' | ')) as query,
      array_agg(to_tsquery(l.config, '''' || terms.term || '''')) as term_queries
    from terms cross join (values ('simple', 'simple'::regconfig)) l(language, config)
    group by l.language, l.config
  ),
  text_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, ts_rank_cd(t."tsv", q.query, 1) as text_score,
      held.terms::double precision / cardinality(q.term_queries) as coverage
    from "better_supabase"."knowledge_chunks" t join queries q on q.language = t."language"::text
    cross join lateral (
      select count(*) as terms from unnest(q.term_queries) term(query) where t."tsv" @@ term.query
    ) held
    where t."tsv" @@ q.query
      and t."document_id" in (select docs.id from docs)
      and (knowledge_search.query_embedding is null or held.terms * 2 >= cardinality(q.term_queries))
    order by text_score desc, document_id, idx
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, x.coverage, row_number() over (order by x.text_score desc, x.document_id, x.idx) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx, v.distance, coalesce(x.coverage, 0) as coverage,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as rank_score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  ),
  scored as (
    select f.document_id, f.idx, f.rank_score, f.coverage, t."document_id"::text || '#' || t."idx"::text as chunk_id, t."content" as content, t."context" as context, t."language"::text as language,
      t."metadata" as metadata, docs.title, docs.source, docs.collection_id, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority,
      case when knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model and docs.model = knowledge_search.model
        then (1 - coalesce(f.distance, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding))::double precision end as similarity
    from fused f
    join "better_supabase"."knowledge_chunks" t on t."document_id" = f.document_id and t."idx" = f.idx
    join docs on docs.id = f.document_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.chunk_id, 'organization_id', r.doc_tenant, 'collection_id', r.collection_id, 'content', r.content, 'context', r.context, 'language', r.language, 'metadata', r.metadata, 'title', r.title, 'source', r.source, 'score', r.score, 'similarity', r.similarity)
    || case when v_neighbours > 0 then jsonb_build_object('neighbours', (
      select coalesce(jsonb_agg(jsonb_build_object('idx', n."idx", 'chunk_id', n."document_id"::text || '#' || n."idx"::text, 'content', n."content") order by n."idx"), '[]')
      from "better_supabase"."knowledge_chunks" n
      where n."document_id" = r.document_id and n."idx" between r.idx - v_neighbours and r.idx + v_neighbours and n."idx" <> r.idx
    )) else '{}'::jsonb end
    order by r.rank_priority desc, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select s.*, (case when v_text_weight is null then s.rank_score else coalesce(s.similarity, 0) + v_text_weight * s.coverage end)::double precision as score
    from scored s
    where s.similarity is null or s.similarity >= coalesce(knowledge_search.min_similarity, -1)
    order by s.rank_priority desc, score desc, s.document_id, s.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) from public, anon;
grant execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) to authenticated, service_role;

-- How much of the true result the approximate index finds: takes a random
-- sample of stored chunks as queries, runs the vector part of
-- knowledge_search for each, and compares it with an exact search. recall_bps is the
-- average share of the k nearest chunks it found, worst_bps the lowest. A chunk
-- as near as the k-th counts, so duplicates don't lower it. index_used is false
-- for a tenant of up to 10000 chunks, which is searched exactly, and when
-- Postgres chose an exact plan by itself.
-- The exact half reads every chunk of the tenant, so run it off peak.
create or replace function "better_supabase"."probe_knowledge_recall"(tenant uuid default null, sample integer default 50, k integer default 8, ef_search integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    raise exception 'sample must be from 1 to 1000' using errcode = '22023', hint = 'KNOWLEDGE_INVALID';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(probe_knowledge_recall.ef_search, 1), 1000)::text, true);
  end if;
  for v_row in
    select t."document_id" as document_id, t."idx" as idx, t."embedding" as embedding, x."embedding_model" as model
    from "better_supabase"."knowledge_chunks" t join "better_supabase"."knowledge_documents" x on x."id" = t."document_id"
    where t."embedding" is not null and x."embedding_model" is not null and t."embedding_model" = x."embedding_model"
      and (x."tenant_id" = probe_knowledge_recall.tenant or x."tenant_id" is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      execute 'select ' || $query$(select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000$query$
        into v_index_used using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := v_index_used and position('embedding_idx' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with vector_hits as (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit $6
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$$;
revoke execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) to service_role;

-- The chunks of a document still waiting for an embedding, for the worker,
-- with the md5 of each content it passes back to set_knowledge_embeddings.
-- content is what the worker embeds: the chunk's context, a blank line and
-- its content, or the content alone.
create or replace function "better_supabase"."pending_knowledge_chunks"(document_id uuid, batch integer default 64)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('idx', x."idx", 'content', case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end, 'hash', md5(case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end)) order by x."idx"), '[]')
  from (
    select * from "better_supabase"."knowledge_chunks" y
    where y."document_id" = pending_knowledge_chunks.document_id and y."embedding" is null
    order by y."idx"
    limit least(greatest(pending_knowledge_chunks.batch, 1), 2048)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) to service_role;

-- Stores embeddings ([{"idx", "hash", "embedding"}], or {"items": list}) and marks the
-- document ready once no chunk is missing one. Returns how many chunks still wait.
-- hash is the md5 of the content that was embedded: a chunk rewritten since
-- then keeps waiting instead of taking a vector of its old text. Every
-- embedding is pinned to a model: the call names it unless the document
-- already has one, and a document keeps one model, so another model is
-- refused while chunks still hold vectors of the first (reembed clears them).
create or replace function "better_supabase"."set_knowledge_embeddings"(document_id uuid, embeddings jsonb, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer;
  v_model text;
  v_effective_model text;
  v_items jsonb := case when jsonb_typeof(set_knowledge_embeddings.embeddings) = 'object' then set_knowledge_embeddings.embeddings -> 'items' else set_knowledge_embeddings.embeddings end;
begin
  select x."embedding_model" into v_model from "better_supabase"."knowledge_documents" x where x."id" = set_knowledge_embeddings.document_id for update;
  v_effective_model := coalesce(set_knowledge_embeddings.model, v_model);
  if v_effective_model is null then
    raise exception 'embeddings need the model that made them' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  if set_knowledge_embeddings.model is not null and v_model is not null
    and set_knowledge_embeddings.model is distinct from v_model then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, v_model, set_knowledge_embeddings.model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  if exists (select 1 from "better_supabase"."knowledge_chunks" t where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is not null and t."embedding_model" is distinct from v_effective_model) then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, coalesce(v_model, 'another model'), v_effective_model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  update "better_supabase"."knowledge_chunks" t set
    "embedding" = (e.value ->> 'embedding')::extensions.vector(1536),
    "embedding_model" = v_effective_model,
    "embedding_hash" = e.value ->> 'hash'
  from jsonb_array_elements(coalesce(v_items, '[]')) e
  where t."document_id" = set_knowledge_embeddings.document_id and t."idx" = (e.value ->> 'idx')::integer
    and md5(case when t."context" is null then t."content" else t."context" || E'\n\n' || t."content" end) = e.value ->> 'hash';
  select count(*)::integer into v_remaining from "better_supabase"."knowledge_chunks" t
  where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is null;
  update "better_supabase"."knowledge_documents" x set
    "status" = better_supabase.as_column_type(case when v_remaining = 0 then 'ready' else x."status"::text end, (null::"better_supabase"."knowledge_documents")."status"),
    "embedding_model" = v_effective_model,
    "updated_at" = now()
  where x."id" = set_knowledge_embeddings.document_id;
  return v_remaining;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) to service_role;

create or replace function "better_supabase"."fail_knowledge_document"(document_id uuid, error text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  update "better_supabase"."knowledge_documents" x set "status" = 'failed', "error" = left(fail_knowledge_document.error, 2000), "updated_at" = now()
  where x."id" = fail_knowledge_document.document_id
  returning true
$$;
revoke execute on function "better_supabase"."fail_knowledge_document"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_knowledge_document"(uuid, text) to service_role;

-- Documents waiting for embeddings, oldest first, for a drain without jobs.
create or replace function "better_supabase"."pending_knowledge_documents"(batch integer default 10)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x."id" order by x."updated_at"), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y where y."status" = 'pending'
    order by y."updated_at"
    limit least(greatest(pending_knowledge_documents.batch, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_documents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_documents"(integer) to service_role;

-- Clears the embeddings of a tenant's documents (all tenants when null)
-- that another model embedded, so the worker embeds them again.
create or replace function "better_supabase"."reembed_knowledge"(tenant uuid default null, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    update "better_supabase"."knowledge_documents" x set "status" = better_supabase.as_column_type('pending', (null::"better_supabase"."knowledge_documents")."status"), "embedding_model" = reembed_knowledge.model, "updated_at" = now()
    where (reembed_knowledge.tenant is null or x."tenant_id" = reembed_knowledge.tenant)
      and (reembed_knowledge.model is null or x."embedding_model" is distinct from reembed_knowledge.model or exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is not null and p."embedding_model" is distinct from reembed_knowledge.model))
      and x."chunk_count" > 0
    returning x."id"
  loop
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null where t."document_id" = v_id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reembed_knowledge"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reembed_knowledge"(uuid, text) to service_role;

-- Counts distinct documents with at least one stored vector, grouped by
-- embedding model.
create or replace function "better_supabase"."count_knowledge_embedded_by_model"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object('model', m.model, 'documents', m.documents) order by m.model nulls last),
    '[]'::jsonb
  )
  from (
    select coalesce(t."embedding_model", x."embedding_model") as model,
      count(distinct x."id")::integer as documents
    from "better_supabase"."knowledge_documents" x
    join "better_supabase"."knowledge_chunks" t on t."document_id" = x."id"
    where t."embedding" is not null
      and (count_knowledge_embedded_by_model.tenant is null or x."tenant_id" = count_knowledge_embedded_by_model.tenant)
    group by 1
  ) m
$$;
revoke execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) to service_role;

-- Clears stored vectors matching source_model (or not matching target_model
-- when source_model is null) in one transaction and returns { documents, chunks }.
-- Retries are no-ops because only chunks with stored vectors are updated.
create or replace function "better_supabase"."invalidate_knowledge_embeddings"(
  tenant uuid default null,
  source_model text default null,
  target_model text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_ids uuid[];
  v_id uuid;
  v_documents integer := 0;
  v_chunks integer := 0;
begin
  with cleared as (
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null
    from "better_supabase"."knowledge_documents" x
    where t."document_id" = x."id"
      and t."embedding" is not null
      and (invalidate_knowledge_embeddings.tenant is null or x."tenant_id" = invalidate_knowledge_embeddings.tenant)
      and (
        (invalidate_knowledge_embeddings.source_model is not null and coalesce(t."embedding_model", x."embedding_model") = invalidate_knowledge_embeddings.source_model)
        or (invalidate_knowledge_embeddings.source_model is null and (invalidate_knowledge_embeddings.target_model is null or coalesce(t."embedding_model", x."embedding_model") is distinct from invalidate_knowledge_embeddings.target_model))
      )
    returning t."document_id" as document_id
  ),
  affected as (
    select distinct document_id from cleared
  ),
  updated as (
    update "better_supabase"."knowledge_documents" x set
      "status" = better_supabase.as_column_type('pending', (null::"better_supabase"."knowledge_documents")."status"),
      "embedding_model" = invalidate_knowledge_embeddings.target_model,
      "updated_at" = now()
    from affected a
    where x."id" = a.document_id
    returning x."id" as id
  )
  select array(select id from updated), (select count(*)::integer from cleared)
  into v_ids, v_chunks;
  v_documents := coalesce(cardinality(v_ids), 0);
  return jsonb_build_object('documents', v_documents, 'chunks', v_chunks);
end;
$$;
revoke execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) to service_role;
-- When a document was last reviewed, by whom, and how often it should be.
-- better_supabase.knowledge_document_reviews is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."knowledge_document_reviews" add column if not exists "document_id" uuid references "better_supabase"."knowledge_documents" ("id") on delete cascade;
alter table "better_supabase"."knowledge_document_reviews" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."knowledge_document_reviews" add column if not exists "reviewed_at" timestamptz;
alter table "better_supabase"."knowledge_document_reviews" add column if not exists "reviewed_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."knowledge_document_reviews" add column if not exists "review_every_days" integer constraint bsb_knowledge_document_reviews_review_every_days_check check ("review_every_days" >= 1 and "review_every_days" <= 3650);
alter table "better_supabase"."knowledge_document_reviews" add column if not exists "created_at" timestamptz not null default now();
create unique index if not exists "knowledge_document_reviews_document_key" on "better_supabase"."knowledge_document_reviews" ("document_id");
create index if not exists "knowledge_document_reviews_tenant_idx" on "better_supabase"."knowledge_document_reviews" ("tenant_id");
create index if not exists "knowledge_document_reviews_reviewed_by_idx" on "better_supabase"."knowledge_document_reviews" ("reviewed_by") where "reviewed_by" is not null;
alter table "better_supabase"."knowledge_document_reviews" enable row level security;
grant select on "better_supabase"."knowledge_document_reviews" to authenticated;
grant all on "better_supabase"."knowledge_document_reviews" to service_role;
create policy bsb_knowledge_document_reviews_select on "better_supabase"."knowledge_document_reviews"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"));

-- One vote per reader and document. A not helpful vote names a reason.
-- better_supabase.knowledge_feedback is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."knowledge_feedback" add column if not exists "document_id" uuid references "better_supabase"."knowledge_documents" ("id") on delete cascade;
alter table "better_supabase"."knowledge_feedback" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."knowledge_feedback" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."knowledge_feedback" add column if not exists "helpful" boolean;
alter table "better_supabase"."knowledge_feedback" add column if not exists "reason" text constraint bsb_knowledge_feedback_reason_check check ("reason" in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other'));
alter table "better_supabase"."knowledge_feedback" add column if not exists "comment" text constraint bsb_knowledge_feedback_comment_check check (length("comment") <= 2000);
alter table "better_supabase"."knowledge_feedback" add column if not exists "created_at" timestamptz not null default now();
create unique index if not exists "knowledge_feedback_vote_key" on "better_supabase"."knowledge_feedback" ("document_id", "user_id");
create index if not exists "knowledge_feedback_tenant_idx" on "better_supabase"."knowledge_feedback" ("tenant_id");
create index if not exists "knowledge_feedback_user_idx" on "better_supabase"."knowledge_feedback" ("user_id");
alter table "better_supabase"."knowledge_feedback" enable row level security;
grant select, insert, update on "better_supabase"."knowledge_feedback" to authenticated;
grant all on "better_supabase"."knowledge_feedback" to service_role;
create policy bsb_knowledge_feedback_select on "better_supabase"."knowledge_feedback"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"));
create policy bsb_knowledge_feedback_insert on "better_supabase"."knowledge_feedback"
  for insert to authenticated
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));
create policy bsb_knowledge_feedback_update on "better_supabase"."knowledge_feedback"
  for update to authenticated
  using (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid())) and (select better_supabase.actor_may_write()))
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));

-- The signals the client scores a document on: its status and chunks, when it
-- was last reviewed and is next due, and the votes with their reasons. Runs as
-- the caller, so a document the caller cannot read is not found.
create or replace function "better_supabase"."knowledge_document_quality"(document_id uuid, default_days integer default 180)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select jsonb_build_object(
    'documentId', x."id",
    'title', x."title",
    'status', x."status",
    'chunkCount', x."chunk_count",
    'updatedAt', x."updated_at",
    'reviewedAt', rv."reviewed_at",
    'reviewEveryDays', coalesce(rv."review_every_days", knowledge_document_quality.default_days),
    'dueAt', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)),
    'stale', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)) < now(),
    'helpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and v."helpful"),
    'notHelpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and not v."helpful"),
    'reasons', coalesce((
      select jsonb_object_agg(g.reason, g.n)
      from (
        select v."reason" as reason, count(*) as n
        from "better_supabase"."knowledge_feedback" v
        where v."document_id" = x."id" and not v."helpful"
        group by v."reason"
      ) g
    ), '{}'::jsonb)
  )
  into v_result
  from "better_supabase"."knowledge_documents" x
  left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
  where x."id" = knowledge_document_quality.document_id;

  if v_result is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  return v_result;
end;
$$;
revoke execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) to authenticated, service_role;

-- The caller's documents of a tenant that are past their review date, oldest
-- first. A document without its own interval uses default_days.
create or replace function "better_supabase"."stale_knowledge_documents"(tenant uuid, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'documentId', s.id,
    'title', s.title,
    'reviewedAt', s.reviewed_at,
    'dueAt', s.due_at
  ) order by s.due_at, s.id), '[]'::jsonb)
  from (
    select x."id" as id, x."title" as title, rv."reviewed_at" as reviewed_at,
      coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", stale_knowledge_documents.default_days)) as due_at
    from "better_supabase"."knowledge_documents" x
    left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
    where x."tenant_id" = stale_knowledge_documents.tenant
  ) s
  where s.due_at < now();
$$;
revoke execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) to authenticated, service_role;

-- Marks a document reviewed now, and optionally sets how often it should be.
-- The owner, a manager of the tenant or the service role may review.
-- @bsb-human-only
create or replace function "better_supabase"."review_knowledge_document"(document_id uuid, every_days integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc record;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."owner_id" as owner
  into v_doc
  from "better_supabase"."knowledge_documents" x
  where x."id" = review_knowledge_document.document_id;

  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;

  if v_doc.id is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.read'), false))) then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.manage'), false))) then
    raise exception 'not allowed to review this knowledge document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  if review_knowledge_document.every_days is not null and review_knowledge_document.every_days not between 1 and 3650 then
    raise exception 'every_days is between 1 and 3650' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_document_reviews" ("document_id", "tenant_id", "reviewed_at", "reviewed_by", "review_every_days")
  values (v_doc.id, v_doc.tenant, now(), auth.uid(), review_knowledge_document.every_days)
  on conflict ("document_id") do update set
    "reviewed_at" = excluded."reviewed_at",
    "reviewed_by" = excluded."reviewed_by",
    "review_every_days" = coalesce(excluded."review_every_days", "better_supabase"."knowledge_document_reviews"."review_every_days");

  return "better_supabase"."knowledge_document_quality"(v_doc.id);
end;
$$;
revoke execute on function "better_supabase"."review_knowledge_document"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."review_knowledge_document"(uuid, integer) to authenticated, service_role;

-- Records the caller's vote on a document they can read, replacing an earlier
-- one. A not helpful vote needs a reason.
create or replace function "better_supabase"."rate_knowledge_document"(document_id uuid, helpful boolean, reason text default null, comment text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if auth.uid() is null then
    raise exception 'only a signed-in user can rate a document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  select x."tenant_id" into v_tenant
  from "better_supabase"."knowledge_documents" x
  where x."id" = rate_knowledge_document.document_id;

  if not found then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not rate_knowledge_document.helpful and rate_knowledge_document.reason is null then
    raise exception 'a not helpful vote needs a reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  if rate_knowledge_document.reason is not null and rate_knowledge_document.reason not in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other') then
    raise exception 'unknown reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_feedback" ("document_id", "tenant_id", "user_id", "helpful", "reason", "comment")
  values (
    rate_knowledge_document.document_id,
    v_tenant,
    auth.uid(),
    rate_knowledge_document.helpful,
    case when rate_knowledge_document.helpful then null else rate_knowledge_document.reason end,
    rate_knowledge_document.comment
  )
  on conflict ("document_id", "user_id") do update set
    "helpful" = excluded."helpful",
    "reason" = excluded."reason",
    "comment" = excluded."comment",
    "created_at" = now();

  return "better_supabase"."knowledge_document_quality"(rate_knowledge_document.document_id);
end;
$$;
revoke execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) from public, anon;
grant execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_documents" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("tenant_id" is null or case when "scope"::text = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_documents" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_documents" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_documents" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_document_reviews" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_document_reviews" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_document_reviews" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_document_reviews" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_feedback" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_feedback" as restrictive
  for insert to public
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_feedback" as restrictive
  for update to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()))
  )
  with check (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_feedback" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_collections" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_collection_readable"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_collections" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_collections" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_collections" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."knowledge_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."knowledge_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What knowledge declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_knowledge"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"knowledge","level":3,"operations":{"read":"knowledge.read","write":"knowledge.write","manage":"knowledge.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_knowledge"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_knowledge"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block-data knowledge
-- @bsb-hash sha256:d9171447297f9e6ed108a4d70cedd38a4799e0559afcbd52a1956c99df13dd84
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block knowledge@11 managed
-- @bsb-hash sha256:a24226393b1547b0d21a414b3b9cc966f2b269695ab72f23bd9a82b05f7da4e1
-- Documents and chunks for retrieval with an embedding and a tsvector each, scoped to an organization, agent, project, chat, user or record (subject) and grouped into collections with a visibility, a priority and grants, plus system documents shared with every tenant; hybrid search with reciprocal rank fusion, chunks that keep their embedding when unchanged, and an embed job per document when jobs is installed. With ai-files and jobs, queue_knowledge_file ingests a file through a job.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Collections group documents. automatic ones show up in every search of
-- their tenant, restricted ones only for their grants and admins, disabled
-- ones in no search. A collection without a tenant is a system collection.
-- audience says who its documents may be quoted to: a search names the
-- audiences it answers for and reads no other collection.
create table "better_supabase"."knowledge_collections" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "name" text not null constraint bsb_knowledge_collections_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text,
  "visibility" text not null default 'automatic' constraint bsb_knowledge_collections_visibility_check check ("visibility" in ('automatic', 'restricted', 'disabled')),
  "audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check check ("audience" ~ '^[a-z0-9][a-z0-9_-]{0,49}$'),
  "priority" integer not null default 0,
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index knowledge_collections_name_key on "better_supabase"."knowledge_collections" ("org_id", "name") nulls not distinct;
create index knowledge_collections_created_by_idx on "better_supabase"."knowledge_collections" ("created_by");
alter table "better_supabase"."knowledge_collections" enable row level security;
revoke all on "better_supabase"."knowledge_collections" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_collections" to authenticated;
grant all on "better_supabase"."knowledge_collections" to service_role;

create table "better_supabase"."knowledge_collection_grants" (
  "collection_id" uuid not null references "better_supabase"."knowledge_collections" ("id") on delete cascade,
  "org_id" uuid,
  "user_id" uuid references auth.users (id) on delete cascade,
  "team_id" text,
  "created_at" timestamptz not null default now(),
  constraint bsb_knowledge_collection_grants_check check (("user_id" is null) <> ("team_id" is null))
);
create unique index knowledge_collection_grants_key on "better_supabase"."knowledge_collection_grants" ("collection_id", "user_id", "team_id") nulls not distinct;
create index knowledge_collection_grants_user_idx on "better_supabase"."knowledge_collection_grants" ("user_id") where "user_id" is not null;
create index knowledge_collection_grants_tenant_idx on "better_supabase"."knowledge_collection_grants" ("org_id") where "org_id" is not null;
alter table "better_supabase"."knowledge_collection_grants" enable row level security;
revoke all on "better_supabase"."knowledge_collection_grants" from public, anon, authenticated;
grant all on "better_supabase"."knowledge_collection_grants" to service_role;

-- Security definer, so the documents policy can check grants the caller
-- can't select.
create or replace function "better_supabase"."knowledge_collection_readable"(collection_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."knowledge_collections" c
    where c."id" = knowledge_collection_readable.collection_id
      and (c."org_id" is null or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', c."org_id", 'knowledge.read'), false))
      and (c."visibility" = 'automatic'
        or (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (c."org_id" is not null and coalesce(better_supabase.can('tenant', c."org_id", 'knowledge.manage'), false)))
        or exists (
          select 1 from "better_supabase"."knowledge_collection_grants" x
          where x."collection_id" = c."id" and (x."user_id" = auth.uid())
        ))
  )
$$;
revoke execute on function "better_supabase"."knowledge_collection_readable"(uuid) from public, anon;
grant execute on function "better_supabase"."knowledge_collection_readable"(uuid) to authenticated, service_role;
create policy bsb_knowledge_collections_read on "better_supabase"."knowledge_collections"
  for select to authenticated
  using ("better_supabase"."knowledge_collection_readable"("id"));

-- Creates a collection. A tenant's admins create its collections; only the
-- service role creates a system collection (tenant null).

create or replace function "better_supabase"."create_knowledge_collection"(
  tenant uuid,
  name text,
  description text default null,
  visibility text default 'automatic',
  priority integer default 0,
  audience text default 'internal'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_knowledge_collection.tenant is not null and coalesce(better_supabase.can('tenant', create_knowledge_collection.tenant, 'knowledge.manage'), false))) then
    raise exception 'only admins add knowledge collections' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_collection.visibility is null or create_knowledge_collection.visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', create_knowledge_collection.visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  if create_knowledge_collection.audience is null or create_knowledge_collection.audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', create_knowledge_collection.audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  insert into "better_supabase"."knowledge_collections" ("org_id", "name", "description", "visibility", "audience", "priority", "created_by")
  values (create_knowledge_collection.tenant, create_knowledge_collection.name, create_knowledge_collection.description, create_knowledge_collection.visibility, create_knowledge_collection.audience, coalesce(create_knowledge_collection.priority, 0), auth.uid())
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_collection"(uuid, text, text, text, integer, text) to authenticated, service_role;

-- Changes the name, description, visibility, audience or priority a patch names.
create or replace function "better_supabase"."update_knowledge_collection"(collection_id uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_visibility text := coalesce(update_knowledge_collection.patch ->> 'visibility', 'automatic');
  v_audience text := update_knowledge_collection.patch ->> 'audience';
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = update_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', update_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if update_knowledge_collection.patch ? 'visibility' then
  if v_visibility is null or v_visibility not in ('automatic', 'restricted', 'disabled') then
    raise exception 'visibility % is not automatic, restricted or disabled', v_visibility using errcode = '22023', hint = 'KNOWLEDGE_VISIBILITY';
  end if;
  end if;
  if update_knowledge_collection.patch ? 'audience' then
  if v_audience is null or v_audience !~ '^[a-z0-9][a-z0-9_-]{0,49}$' then
    raise exception 'audience % is not a lowercase slug of at most 50 characters', v_audience using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE';
  end if;
  end if;
  update "better_supabase"."knowledge_collections" x set
    "name" = coalesce(update_knowledge_collection.patch ->> 'name', x."name"),
    "description" = case when update_knowledge_collection.patch ? 'description' then update_knowledge_collection.patch ->> 'description' else x."description" end,
    "visibility" = case when update_knowledge_collection.patch ? 'visibility' then v_visibility else x."visibility" end,
    "audience" = case when update_knowledge_collection.patch ? 'audience' then v_audience else x."audience" end,
    "priority" = coalesce((update_knowledge_collection.patch ->> 'priority')::integer, x."priority"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'audience', v_row."audience", 'priority', v_row."priority", 'created_by', v_row."created_by", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_knowledge_collection"(uuid, jsonb) to authenticated, service_role;

-- Deletes a collection; its documents stay, without a collection.
create or replace function "better_supabase"."delete_knowledge_collection"(collection_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = delete_knowledge_collection.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', delete_knowledge_collection.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  delete from "better_supabase"."knowledge_collections" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_collection"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant, system ones included,
-- highest priority first.
create or replace function "better_supabase"."list_knowledge_collections"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."priority" desc, x."name"), '[]')
  from "better_supabase"."knowledge_collections" x
  where x."org_id" = list_knowledge_collections.tenant or x."org_id" is null
$$;
revoke execute on function "better_supabase"."list_knowledge_collections"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collections"(uuid) to authenticated, service_role;

-- The collections the caller can read in a tenant as a keyset page (ADR 1077),
-- system ones included, highest priority first. filters is { visibility (a
-- value or a list), search (name, description), sort (priority, name,
-- createdAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. audience filters like visibility.
create or replace function "better_supabase"."page_knowledge_collections"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_collections.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility', 'audience') then
      raise exception 'facet is one of visibility, audience' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text when 'audience' then (x."audience")::text end) as v
      from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('priority', 'name', 'createdAt') then
    raise exception 'sort is one of priority, name, createdAt' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."priority" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'priority' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."priority")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."priority" <= (v_after ->> 0)::integer and ((x."priority" < (v_after ->> 0)::integer) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text) or (x."priority" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid))))
      order by x."priority" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_COLLECTION_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."knowledge_collections" x
      where (x."org_id" = page_knowledge_collections.tenant or x."org_id" is null)
        and (not (v_filters -> 'visibility' is not null and jsonb_typeof(v_filters -> 'visibility') <> 'null' and not (jsonb_typeof(v_filters -> 'visibility') = 'array' and jsonb_array_length(v_filters -> 'visibility') = 0)) or (x."visibility")::text = any((case when jsonb_typeof(v_filters -> 'visibility') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'visibility')) else array[v_filters ->> 'visibility'] end)::text[]))
        and (not (v_filters -> 'audience' is not null and jsonb_typeof(v_filters -> 'audience') <> 'null' and not (jsonb_typeof(v_filters -> 'audience') = 'array' and jsonb_array_length(v_filters -> 'audience') = 0)) or (x."audience")::text = any((case when jsonb_typeof(v_filters -> 'audience') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'audience')) else array[v_filters ->> 'audience'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."description" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_collections"(uuid, jsonb) to authenticated, service_role;

-- One collection the caller can read, or null.
create or replace function "better_supabase"."get_knowledge_collection"(collection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'audience', x."audience", 'priority', x."priority", 'created_by', x."created_by", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_collections" x where x."id" = get_knowledge_collection.collection_id
$$;
revoke execute on function "better_supabase"."get_knowledge_collection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_collection"(uuid) to authenticated, service_role;

-- Grants a user or a team a restricted collection, or revokes it. Returns
-- whether anything changed. The grant keeps the collection's tenant.
create or replace function "better_supabase"."set_knowledge_collection_grant"(collection_id uuid, user_id uuid default null, team_id text default null, granted boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = set_knowledge_collection_grant.collection_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', set_knowledge_collection_grant.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if (set_knowledge_collection_grant.user_id is null) = (set_knowledge_collection_grant.team_id is null) then
    raise exception 'name a user or a team' using errcode = '22023', hint = 'KNOWLEDGE_GRANT';
  end if;
  if set_knowledge_collection_grant.granted then
    insert into "better_supabase"."knowledge_collection_grants" ("collection_id", "org_id", "user_id", "team_id")
    values (v_row."id", v_row."org_id", set_knowledge_collection_grant.user_id, set_knowledge_collection_grant.team_id)
    on conflict do nothing;
  else
    delete from "better_supabase"."knowledge_collection_grants" x
    where x."collection_id" = v_row."id"
      and x."user_id" is not distinct from set_knowledge_collection_grant.user_id
      and x."team_id" is not distinct from set_knowledge_collection_grant.team_id;
  end if;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."set_knowledge_collection_grant"(uuid, uuid, text, boolean) to authenticated, service_role;

-- The grants of a collection, for its admins.
create or replace function "better_supabase"."list_knowledge_collection_grants"(collection_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_collections"%rowtype;
begin
  select * into v_row from "better_supabase"."knowledge_collections" x where x."id" = list_knowledge_collection_grants.collection_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'knowledge.manage'), false))) then
    raise exception 'collection % not found', list_knowledge_collection_grants.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('user_id', x."user_id", 'team_id', x."team_id", 'created_at', x."created_at") order by x."created_at"), '[]')
    from "better_supabase"."knowledge_collection_grants" x where x."collection_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) from public, anon;
grant execute on function "better_supabase"."list_knowledge_collection_grants"(uuid) to authenticated, service_role;

-- Documents for retrieval: uploaded files, pasted text and synced rows, split
-- into chunks with an embedding and a tsvector each. The app chunks and
-- embeds; the database stores, scopes and searches.
create table "better_supabase"."knowledge_documents" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "owner_id" uuid references auth.users (id) on delete cascade,
  "scope" text not null default 'user' constraint bsb_knowledge_documents_scope_check check ("scope" in ('organization', 'agent', 'project', 'chat', 'user', 'subject')),
  "scope_id" uuid,
  "file_id" uuid,
  "title" text not null constraint bsb_knowledge_documents_title_check check (length("title") >= 1 and length("title") <= 500),
  "source" text,
  "metadata" jsonb not null default '{}' constraint bsb_knowledge_documents_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "status" text not null default 'pending' constraint bsb_knowledge_documents_status_check check ("status" in ('pending', 'ready', 'failed')),
  "error" text,
  "chunk_count" integer not null default 0,
  "embedding_model" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_knowledge_documents_check check (("scope" in ('organization', 'subject')) = ("scope_id" is null)),
  constraint bsb_knowledge_documents_system_check check ("org_id" is not null or ("scope" = 'organization' and "owner_id" is null))
);
alter table "better_supabase"."knowledge_documents" add column "collection_id" uuid references "better_supabase"."knowledge_collections" ("id") on delete set null;
alter table "better_supabase"."knowledge_documents" add column "subject_type" text constraint bsb_knowledge_documents_subject_type_check check (length("subject_type") >= 1 and length("subject_type") <= 100);
alter table "better_supabase"."knowledge_documents" add column "subject_id" text constraint bsb_knowledge_documents_subject_id_check check (length("subject_id") >= 1 and length("subject_id") <= 200);
alter table "better_supabase"."knowledge_documents" add constraint bsb_knowledge_documents_subject_check check (("scope" = 'subject') = ("subject_type" is not null and "subject_id" is not null));
create index knowledge_documents_subject_idx on "better_supabase"."knowledge_documents" ("subject_type", "subject_id") where "subject_type" is not null;
create index knowledge_documents_tenant_idx on "better_supabase"."knowledge_documents" ("org_id", "scope", "scope_id");
create index knowledge_documents_owner_idx on "better_supabase"."knowledge_documents" ("owner_id") where "owner_id" is not null;
create index knowledge_documents_collection_idx on "better_supabase"."knowledge_documents" ("collection_id") where "collection_id" is not null;
create index knowledge_documents_file_idx on "better_supabase"."knowledge_documents" ("file_id") where "file_id" is not null;
create index knowledge_documents_pending_idx on "better_supabase"."knowledge_documents" ("updated_at") where "status" = 'pending';
alter table "better_supabase"."knowledge_documents" enable row level security;
revoke all on "better_supabase"."knowledge_documents" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_documents" to authenticated;
grant all on "better_supabase"."knowledge_documents" to service_role;
create policy bsb_knowledge_documents_read on "better_supabase"."knowledge_documents"
  for select to authenticated
  using (("org_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "org_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "org_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")));

-- A chunk is visible when its document is, so search inherits the scopes.
-- context is a prefix that places the chunk in its document (a title, a
-- heading path, a sentence a model wrote): the embedding and the full-text
-- index cover it with the content, and a hit returns it apart. language is the
-- text search configuration of the chunk, one of options.languages.
create table "better_supabase"."knowledge_chunks" (
  "document_id" uuid not null references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "idx" integer not null constraint bsb_knowledge_chunks_idx_check check ("idx" >= 0),
  "content" text not null constraint bsb_knowledge_chunks_content_check check (length("content") > 0),
  "context" text constraint bsb_knowledge_chunks_context_check check (length("context") <= 4000),
  "language" text not null default 'simple' constraint bsb_knowledge_chunks_language_check check ("language" in ('simple')),
  "token_count" integer,
  "embedding" extensions.vector(1536),
  "embedding_model" text,
  "embedding_hash" text,
  "metadata" jsonb not null default '{}',
  "tsv" tsvector generated always as (to_tsvector('simple'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end)) stored,
  primary key ("document_id", "idx")
);
create index knowledge_chunks_embedding_idx on "better_supabase"."knowledge_chunks" using hnsw ("embedding" extensions.vector_cosine_ops);
create index knowledge_chunks_tsv_idx on "better_supabase"."knowledge_chunks" using gin ("tsv");
create index knowledge_chunks_pending_idx on "better_supabase"."knowledge_chunks" ("document_id", "idx") where "embedding" is null;
alter table "better_supabase"."knowledge_chunks" enable row level security;
revoke all on "better_supabase"."knowledge_chunks" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_chunks" to authenticated;
grant all on "better_supabase"."knowledge_chunks" to service_role;
create policy bsb_knowledge_chunks_read on "better_supabase"."knowledge_chunks"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "document_id"));

-- Creates a document for the caller (or for owner, as the service role).
-- Organization and agent knowledge needs the manage permission. Only the
-- service role creates a system document (tenant null, organization scope).
-- A document joins a collection of its tenant, or a system collection.
-- Subject knowledge names a record (subject_type, subject_id) of the tenant
-- that the caller can read, and is read only by those who can read it.

create or replace function "better_supabase"."create_knowledge_document"(
  tenant uuid,
  title text,
  scope text default 'user',
  scope_id uuid default null,
  file_id uuid default null,
  source text default null,
  metadata jsonb default '{}',
  owner uuid default null,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then create_knowledge_document.owner else auth.uid() end;
  v_scope_id uuid := create_knowledge_document.scope_id;
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and (auth.uid() is null or create_knowledge_document.tenant is null or not coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.write'), false)) then
    raise exception 'you may not add knowledge here' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.tenant is null then
    v_owner := null;
  end if;
  if create_knowledge_document.collection_id is not null and not exists (
    select 1 from "better_supabase"."knowledge_collections" kc
    where kc."id" = create_knowledge_document.collection_id
      and (kc."org_id" is null or kc."org_id" = create_knowledge_document.tenant)
      and "better_supabase"."knowledge_collection_readable"(kc."id")
  ) then
    raise exception 'collection % not found', create_knowledge_document.collection_id using errcode = 'P0002', hint = 'KNOWLEDGE_COLLECTION_NOT_FOUND';
  end if;
  if create_knowledge_document.scope in ('organization', 'agent') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_knowledge_document.tenant, 'knowledge.manage'), false)) then
    raise exception 'only admins add % knowledge', create_knowledge_document.scope using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;
  if create_knowledge_document.scope = 'user' then
    v_scope_id := coalesce(v_scope_id, v_owner);
    if v_scope_id is null or v_scope_id is distinct from v_owner then
      raise exception 'user knowledge belongs to its owner' using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
    end if;
  end if;
  if create_knowledge_document.scope is null
    or create_knowledge_document.scope not in ('organization', 'agent', 'project', 'chat', 'user')
    or (create_knowledge_document.scope in ('organization', 'subject')) <> (v_scope_id is null) then
    raise exception '% knowledge needs %', create_knowledge_document.scope, case when create_knowledge_document.scope in ('organization', 'subject') then 'no scope_id' else 'a scope_id' end using errcode = '22023', hint = 'KNOWLEDGE_SCOPE';
  end if;
  if (create_knowledge_document.scope = 'subject') <> (create_knowledge_document.subject_type is not null and create_knowledge_document.subject_id is not null)
    or (create_knowledge_document.scope <> 'subject' and (create_knowledge_document.subject_type is not null or create_knowledge_document.subject_id is not null)) then
    raise exception 'subject knowledge needs subject_type and subject_id, and other scopes neither' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if create_knowledge_document.scope = 'chat' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or false) then
    raise exception 'chat % not found', v_scope_id using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "better_supabase"."knowledge_documents" ("org_id", "owner_id", "scope", "scope_id", "file_id", "title", "collection_id", "source", "metadata", "subject_type", "subject_id")
  values (create_knowledge_document.tenant, v_owner, create_knowledge_document.scope, v_scope_id, create_knowledge_document.file_id, create_knowledge_document.title, create_knowledge_document.collection_id, create_knowledge_document.source, coalesce(create_knowledge_document.metadata, '{}'), create_knowledge_document.subject_type, create_knowledge_document.subject_id)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_knowledge_document"(uuid, text, text, uuid, uuid, text, jsonb, uuid, uuid, text, text) to authenticated, service_role;

-- Replaces a document's chunks. A chunk whose text is unchanged keeps its
-- embedding unless the model changed; the rest wait for the embed job.
-- chunks is a list of {content, context, language, tokens, metadata}, or
-- {"items": list}. A chunk whose context changed is embedded again, since its
-- vector covers the context.
create or replace function "better_supabase"."write_knowledge_chunks"(document_id uuid, chunks jsonb, model text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
  v_count integer;
  v_keep boolean;
  v_items jsonb := case when jsonb_typeof(write_knowledge_chunks.chunks) = 'object' then write_knowledge_chunks.chunks -> 'items' else write_knowledge_chunks.chunks end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = write_knowledge_chunks.document_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'knowledge.manage'), false)) then
    raise exception 'document % not found', document_id using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;
  if coalesce(jsonb_typeof(v_items), '') <> 'array' or jsonb_array_length(v_items) > 10000 then
    raise exception 'chunks must be an array of at most 10000 chunks' using errcode = '22023', hint = 'KNOWLEDGE_CHUNKS';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_items) e
    where e.value ->> 'language' is not null and e.value ->> 'language' not in ('simple')
  ) then
    raise exception 'a chunk names a language outside options.languages' using errcode = '22023', hint = 'KNOWLEDGE_LANGUAGE';
  end if;
  v_count := jsonb_array_length(v_items);
  v_keep := write_knowledge_chunks.model is not distinct from v_row."embedding_model" or write_knowledge_chunks.model is null;
  insert into "better_supabase"."knowledge_chunks" as t ("document_id", "idx", "content", "context", "language", "token_count", "metadata")
  select v_row."id", (e.ord - 1)::integer, e.value ->> 'content', nullif(e.value ->> 'context', ''), coalesce(e.value ->> 'language', 'simple'), (e.value ->> 'tokens')::integer, coalesce(e.value -> 'metadata', '{}')
  from jsonb_array_elements(v_items) with ordinality e(value, ord)
  on conflict ("document_id", "idx") do update set
    "content" = excluded."content",
    "context" = excluded."context",
    "language" = excluded."language",
    "token_count" = excluded."token_count",
    "metadata" = excluded."metadata",
    "embedding" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding" end,
    "embedding_model" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_model" end,
    "embedding_hash" = case when v_keep and t."embedding_hash" = md5(case when excluded."context" is null then excluded."content" else excluded."context" || E'\n\n' || excluded."content" end) and (write_knowledge_chunks.model is null or t."embedding_model" = write_knowledge_chunks.model) then t."embedding_hash" end;
  delete from "better_supabase"."knowledge_chunks" x where x."document_id" = v_row."id" and x."idx" >= v_count;
  update "better_supabase"."knowledge_documents" x set
    "status" = case when exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is null) then 'pending' else 'ready' end,
    "error" = null,
    "chunk_count" = v_count,
    "embedding_model" = coalesce(write_knowledge_chunks.model, x."embedding_model"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" = 'pending' then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'owner_id', v_row."owner_id", 'scope', v_row."scope", 'scope_id', v_row."scope_id", 'file_id', v_row."file_id", 'title', v_row."title", 'source', v_row."source", 'metadata', v_row."metadata", 'status', v_row."status", 'error', v_row."error", 'chunk_count', v_row."chunk_count", 'embedding_model', v_row."embedding_model", 'collection_id', v_row."collection_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."write_knowledge_chunks"(uuid, jsonb, text) to authenticated, service_role;

create or replace function "better_supabase"."get_knowledge_document"(document_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."knowledge_documents" x where x."id" = get_knowledge_document.document_id
$$;
revoke execute on function "better_supabase"."get_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."get_knowledge_document"(uuid) to authenticated, service_role;

-- The documents the caller can read in a tenant, newest first. With a
-- collection, its documents, system ones included. With a record, the
-- subject knowledge about it.

create or replace function "better_supabase"."list_knowledge_documents"(
  tenant uuid,
  scope text default null,
  scope_id uuid default null,
  max_rows integer default 100,
  collection_id uuid default null,
  subject_type text default null,
  subject_id text default null
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."created_at" desc), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y
    where (y."org_id" = list_knowledge_documents.tenant or (y."org_id" is null and list_knowledge_documents.collection_id is not null))
      and (list_knowledge_documents.collection_id is null or y."collection_id" = list_knowledge_documents.collection_id)
      and (list_knowledge_documents.scope is null or y."scope" = list_knowledge_documents.scope)
      and (list_knowledge_documents.scope_id is null or y."scope_id" = list_knowledge_documents.scope_id)
      and (list_knowledge_documents.subject_type is null or y."subject_type" = list_knowledge_documents.subject_type)
      and (list_knowledge_documents.subject_id is null or y."subject_id" = list_knowledge_documents.subject_id)
    order by y."created_at" desc
    limit least(greatest(list_knowledge_documents.max_rows, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."list_knowledge_documents"(uuid, text, uuid, integer, uuid, text, text) to authenticated, service_role;

-- The documents the caller can read in a tenant as a keyset page (ADR 1077).
-- filters is { collectionId (one uuid), scopeId (one uuid), subjectType, subjectId,
-- scope (a value or a list), status (a value or a list), search (title), sort
-- (createdAt, title), direction, facet, count, limit, after, paged,
-- total, totalCap }. With a collection, its documents, system ones included.
create or replace function "better_supabase"."page_knowledge_documents"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_knowledge_documents.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_collection text := nullif(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters #>> '{collectionId,0}' else v_filters ->> 'collectionId' end, '');
  v_scope_id text := nullif(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters #>> '{scopeId,0}' else v_filters ->> 'scopeId' end, '');
  v_subject_type text := nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '');
  v_subject_id text := nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '');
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
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'collectionId') = 'array' then v_filters -> 'collectionId' when jsonb_typeof(v_filters -> 'collectionId') in ('string', 'number') then jsonb_build_array(v_filters -> 'collectionId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') or exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'scopeId') = 'array' then v_filters -> 'scopeId' when jsonb_typeof(v_filters -> 'scopeId') in ('string', 'number') then jsonb_build_array(v_filters -> 'scopeId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'collectionId and scopeId are uuids' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('scope', 'status') then
      raise exception 'facet is one of scope, status' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'scope' then (x."scope")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'title') then
    raise exception 'sort is one of createdAt, title' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."title") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'KNOWLEDGE_DOCUMENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'owner_id', x."owner_id", 'scope', x."scope", 'scope_id', x."scope_id", 'file_id', x."file_id", 'title', x."title", 'source', x."source", 'metadata', x."metadata", 'status', x."status", 'error', x."error", 'chunk_count', x."chunk_count", 'embedding_model', x."embedding_model", 'collection_id', x."collection_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."title"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(x."title") <= (v_after ->> 0)::text and ((lower(x."title") < (v_after ->> 0)::text) or (lower(x."title") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."title") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."knowledge_documents" x
      where (x."org_id" = page_knowledge_documents.tenant or (x."org_id" is null and v_collection is not null))
        and (v_collection is null or x."collection_id" = v_collection::uuid)
        and (not (v_filters -> 'scope' is not null and jsonb_typeof(v_filters -> 'scope') <> 'null' and not (jsonb_typeof(v_filters -> 'scope') = 'array' and jsonb_array_length(v_filters -> 'scope') = 0)) or (x."scope")::text = any((case when jsonb_typeof(v_filters -> 'scope') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'scope')) else array[v_filters ->> 'scope'] end)::text[]))
        and (v_scope_id is null or x."scope_id" = v_scope_id::uuid)
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (v_subject_type is null or x."subject_type" = v_subject_type)
        and (v_subject_id is null or x."subject_id" = v_subject_id)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_knowledge_documents"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."delete_knowledge_document"(document_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."knowledge_documents"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."knowledge_documents" x where x."id" = delete_knowledge_document.document_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'knowledge.manage'), false)) then
    return false;
  end if;
  delete from "better_supabase"."knowledge_documents" x where x."id" = v_row."id";
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_knowledge_document"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_knowledge_document"(uuid) to authenticated, service_role;

-- Hybrid search over the chunks the caller can read: the vector and the
-- full-text rankings fused with reciprocal rank fusion (k = 60), or their
-- scores with text_weight. Up to
-- 10000 searched chunks are all compared. More go through the index, whose
-- iterative scan gives up after hnsw.max_scan_tuples rows of every tenant, so
-- they are compared as well when it finds too few. scopes is a
-- list of {"scope", "id"} objects ({"scope": "subject", "type", "id"} for a
-- record), or {"items": list}; null searches every scope. collections limits it to those collections. System documents count
-- in every tenant, disabled collections in none, and a collection with a
-- higher priority ranks its chunks first, or ranks them by score alone when
-- priority_order is false.
-- audiences names who the answer is for. Only collections with one of those
-- audiences are read, and a document outside any collection counts as
-- 'internal'. The filter holds for every caller, the service role
-- included, and a search that names no audience fails with
-- KNOWLEDGE_AUDIENCE_REQUIRED.
-- The text half matches a chunk that holds any term of the query, in the
-- chunk's own language, and ranks by cover density. With a query embedding a
-- text hit needs at least half of the terms. Stop words of every configured
-- language are dropped from the query first.
-- Returns a JSON array of {document_id, idx, chunk_id, organization_id,
-- collection_id, content, context, language, metadata, title, source, score,
-- similarity}; chunk_id is the document id and idx joined by '#', and organization_id is null for a
-- system document. similarity is the cosine similarity to the query
-- embedding, or null when the chunk has no vector of the query's model; a hit
-- whose similarity is known and below min_similarity is dropped. neighbours
-- adds to each hit the chunks up to that many places before and after it in
-- its document, as {idx, chunk_id, content}, at most 5 each way.
-- text_weight fuses scores instead of ranks when the search has a query
-- embedding: score is the similarity plus text_weight (0 to 1) times the share
-- of the query's terms the chunk holds. Rank fusion lets the best text hit
-- pass a closer vector hit; score fusion keeps the vector order unless the
-- text difference outweighs the similarity difference.
-- The custom plan setting lets the planner fold the null
-- collections parameter, so the collection filter can use its index. A
-- query embedding needs the model that made it: only chunks of documents
-- embedded by that model are compared, since vectors of two models live in
-- different spaces. ef_search sets hnsw.ef_search for this call: a higher value
-- finds more of the true neighbours and takes longer.

create or replace function "better_supabase"."knowledge_search"(
  tenant uuid,
  query_embedding extensions.vector default null,
  query_text text default null,
  scopes jsonb default null,
  k integer default 8,
  filter jsonb default null,
  collections uuid[] default null,
  priority_order boolean default true,
  model text default null,
  ef_search integer default null,
  audiences text[] default null,
  min_similarity double precision default null,
  neighbours integer default 0,
  text_weight double precision default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
set plan_cache_mode = force_custom_plan
as $$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_neighbours integer := least(greatest(coalesce(knowledge_search.neighbours, 0), 0), 5);
  v_text_weight double precision := case when knowledge_search.query_embedding is not null and knowledge_search.text_weight is not null then least(greatest(knowledge_search.text_weight, 0), 1) end;
  v_rows jsonb;
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if coalesce(cardinality(knowledge_search.audiences), 0) = 0 then
    raise exception 'a knowledge search names the audiences it answers for' using errcode = '22023', hint = 'KNOWLEDGE_AUDIENCE_REQUIRED';
  end if;
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(knowledge_search.ef_search, 1), 1000)::text, true);
  end if;
  with docs as materialized (
    select x."id" as id, x."org_id" as doc_tenant, x."title" as title, x."source" as source, x."collection_id" as collection_id, x."embedding_model" as model, x."chunk_count" as chunks, coalesce((select kc."priority" from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id"), 0) as priority from "better_supabase"."knowledge_documents" x
    where (x."org_id" = knowledge_search.tenant or x."org_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter)
  ),
  index_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
    from "better_supabase"."knowledge_chunks" t
    where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."org_id" = knowledge_search.tenant or x."org_id" is null)
      and ((x."collection_id" is null and 'internal' = any(knowledge_search.audiences)) or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled' and kc."audience" = any(knowledge_search.audiences)))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter) and x."embedding_model" = knowledge_search.model)
      and (select coalesce(sum(docs.chunks), 0) from docs where docs.model = knowledge_search.model) > 10000
    order by t."embedding" operator(extensions.<=>) knowledge_search.query_embedding
    limit v_candidates
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= v_candidates
    union all
    select * from (
      select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
      from "better_supabase"."knowledge_chunks" t
      where knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model
      and t."document_id" = any(array(select docs.id from docs where docs.model = knowledge_search.model))
      order by (t."embedding" operator(extensions.<=>) knowledge_search.query_embedding) + 0
      limit v_candidates
    ) e where (select count(*) from index_hits) < v_candidates
  ),
  vector_ranked as (
    select h.document_id, h.idx, h.distance, row_number() over (order by h.distance, h.document_id, h.idx) as rank from vector_hits h
  ),
  terms as materialized (
    select w.term
    from unnest(tsvector_to_array(to_tsvector('simple'::regconfig, coalesce(knowledge_search.query_text, '')))) w(term)
    where w.term !~ '[''\\]'
      and length(to_tsvector('simple'::regconfig, w.term)) > 0
  ),
  queries as materialized (
    select l.language,
      to_tsquery(l.config, string_agg('''' || terms.term || '''', ' | ')) as query,
      array_agg(to_tsquery(l.config, '''' || terms.term || '''')) as term_queries
    from terms cross join (values ('simple', 'simple'::regconfig)) l(language, config)
    group by l.language, l.config
  ),
  text_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, ts_rank_cd(t."tsv", q.query, 1) as text_score,
      held.terms::double precision / cardinality(q.term_queries) as coverage
    from "better_supabase"."knowledge_chunks" t join queries q on q.language = t."language"
    cross join lateral (
      select count(*) as terms from unnest(q.term_queries) term(query) where t."tsv" @@ term.query
    ) held
    where t."tsv" @@ q.query
      and t."document_id" in (select docs.id from docs)
      and (knowledge_search.query_embedding is null or held.terms * 2 >= cardinality(q.term_queries))
    order by text_score desc, document_id, idx
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, x.coverage, row_number() over (order by x.text_score desc, x.document_id, x.idx) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx, v.distance, coalesce(x.coverage, 0) as coverage,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as rank_score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  ),
  scored as (
    select f.document_id, f.idx, f.rank_score, f.coverage, t."document_id"::text || '#' || t."idx"::text as chunk_id, t."content" as content, t."context" as context, t."language" as language,
      t."metadata" as metadata, docs.title, docs.source, docs.collection_id, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority,
      case when knowledge_search.query_embedding is not null and t."embedding" is not null and t."embedding_model" = knowledge_search.model and docs.model = knowledge_search.model
        then (1 - coalesce(f.distance, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding))::double precision end as similarity
    from fused f
    join "better_supabase"."knowledge_chunks" t on t."document_id" = f.document_id and t."idx" = f.idx
    join docs on docs.id = f.document_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.chunk_id, 'organization_id', r.doc_tenant, 'collection_id', r.collection_id, 'content', r.content, 'context', r.context, 'language', r.language, 'metadata', r.metadata, 'title', r.title, 'source', r.source, 'score', r.score, 'similarity', r.similarity)
    || case when v_neighbours > 0 then jsonb_build_object('neighbours', (
      select coalesce(jsonb_agg(jsonb_build_object('idx', n."idx", 'chunk_id', n."document_id"::text || '#' || n."idx"::text, 'content', n."content") order by n."idx"), '[]')
      from "better_supabase"."knowledge_chunks" n
      where n."document_id" = r.document_id and n."idx" between r.idx - v_neighbours and r.idx + v_neighbours and n."idx" <> r.idx
    )) else '{}'::jsonb end
    order by r.rank_priority desc, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select s.*, (case when v_text_weight is null then s.rank_score else coalesce(s.similarity, 0) + v_text_weight * s.coverage end)::double precision as score
    from scored s
    where s.similarity is null or s.similarity >= coalesce(knowledge_search.min_similarity, -1)
    order by s.rank_priority desc, score desc, s.document_id, s.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) from public, anon;
grant execute on function "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer, text[], double precision, integer, double precision) to authenticated, service_role;

-- How much of the true result the approximate index finds: takes a random
-- sample of stored chunks as queries, runs the vector part of
-- knowledge_search for each, and compares it with an exact search. recall_bps is the
-- average share of the k nearest chunks it found, worst_bps the lowest. A chunk
-- as near as the k-th counts, so duplicates don't lower it. index_used is false
-- for a tenant of up to 10000 chunks, which is searched exactly, and when
-- Postgres chose an exact plan by itself.
-- The exact half reads every chunk of the tenant, so run it off peak.
create or replace function "better_supabase"."probe_knowledge_recall"(tenant uuid default null, sample integer default 50, k integer default 8, ef_search integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    raise exception 'sample must be from 1 to 1000' using errcode = '22023', hint = 'KNOWLEDGE_INVALID';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(probe_knowledge_recall.ef_search, 1), 1000)::text, true);
  end if;
  for v_row in
    select t."document_id" as document_id, t."idx" as idx, t."embedding" as embedding, x."embedding_model" as model
    from "better_supabase"."knowledge_chunks" t join "better_supabase"."knowledge_documents" x on x."id" = t."document_id"
    where t."embedding" is not null and x."embedding_model" is not null and t."embedding_model" = x."embedding_model"
      and (x."org_id" = probe_knowledge_recall.tenant or x."org_id" is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."org_id" = $4 or x."org_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."org_id" = $4 or x."org_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."org_id" = $4 or x."org_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      execute 'select ' || $query$(select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."org_id" = $4 or x."org_id" is null) and x."embedding_model" = $5) > 10000$query$
        into v_index_used using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := v_index_used and position('embedding_idx' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with index_hits as materialized (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."org_id" = $4 or x."org_id" is null) and x."embedding_model" = $5)
      and (select coalesce(sum(x."chunk_count"), 0) from "better_supabase"."knowledge_documents" x where (x."org_id" = $4 or x."org_id" is null) and x."embedding_model" = $5) > 10000
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ),
  vector_hits as materialized (
    select * from index_hits where (select count(*) from index_hits) >= least($6 * 4, 400)
    union all
    select * from (
      select t."embedding" operator(extensions.<=>) $1 as distance
      from "better_supabase"."knowledge_chunks" t
      where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."org_id" = $4 or x."org_id" is null) and x."embedding_model" = $5)
      order by (t."embedding" operator(extensions.<=>) $1) + 0
      limit least($6 * 4, 400)
    ) e where (select count(*) from index_hits) < least($6 * 4, 400)
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$with vector_hits as (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and t."embedding_model" = $5 and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."org_id" = $4 or x."org_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit $6
  )
  select n.distance from vector_hits n order by n.distance limit $6$query$ || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$$;
revoke execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) to service_role;

-- The chunks of a document still waiting for an embedding, for the worker,
-- with the md5 of each content it passes back to set_knowledge_embeddings.
-- content is what the worker embeds: the chunk's context, a blank line and
-- its content, or the content alone.
create or replace function "better_supabase"."pending_knowledge_chunks"(document_id uuid, batch integer default 64)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('idx', x."idx", 'content', case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end, 'hash', md5(case when x."context" is null then x."content" else x."context" || E'\n\n' || x."content" end)) order by x."idx"), '[]')
  from (
    select * from "better_supabase"."knowledge_chunks" y
    where y."document_id" = pending_knowledge_chunks.document_id and y."embedding" is null
    order by y."idx"
    limit least(greatest(pending_knowledge_chunks.batch, 1), 2048)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_chunks"(uuid, integer) to service_role;

-- Stores embeddings ([{"idx", "hash", "embedding"}], or {"items": list}) and marks the
-- document ready once no chunk is missing one. Returns how many chunks still wait.
-- hash is the md5 of the content that was embedded: a chunk rewritten since
-- then keeps waiting instead of taking a vector of its old text. Every
-- embedding is pinned to a model: the call names it unless the document
-- already has one, and a document keeps one model, so another model is
-- refused while chunks still hold vectors of the first (reembed clears them).
create or replace function "better_supabase"."set_knowledge_embeddings"(document_id uuid, embeddings jsonb, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer;
  v_model text;
  v_effective_model text;
  v_items jsonb := case when jsonb_typeof(set_knowledge_embeddings.embeddings) = 'object' then set_knowledge_embeddings.embeddings -> 'items' else set_knowledge_embeddings.embeddings end;
begin
  select x."embedding_model" into v_model from "better_supabase"."knowledge_documents" x where x."id" = set_knowledge_embeddings.document_id for update;
  v_effective_model := coalesce(set_knowledge_embeddings.model, v_model);
  if v_effective_model is null then
    raise exception 'embeddings need the model that made them' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  if set_knowledge_embeddings.model is not null and v_model is not null
    and set_knowledge_embeddings.model is distinct from v_model then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, v_model, set_knowledge_embeddings.model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  if exists (select 1 from "better_supabase"."knowledge_chunks" t where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is not null and t."embedding_model" is distinct from v_effective_model) then
    raise exception 'document % is embedded by %, not %', set_knowledge_embeddings.document_id, coalesce(v_model, 'another model'), v_effective_model using errcode = '22023', hint = 'KNOWLEDGE_MODEL_MISMATCH';
  end if;
  update "better_supabase"."knowledge_chunks" t set
    "embedding" = (e.value ->> 'embedding')::extensions.vector(1536),
    "embedding_model" = v_effective_model,
    "embedding_hash" = e.value ->> 'hash'
  from jsonb_array_elements(coalesce(v_items, '[]')) e
  where t."document_id" = set_knowledge_embeddings.document_id and t."idx" = (e.value ->> 'idx')::integer
    and md5(case when t."context" is null then t."content" else t."context" || E'\n\n' || t."content" end) = e.value ->> 'hash';
  select count(*)::integer into v_remaining from "better_supabase"."knowledge_chunks" t
  where t."document_id" = set_knowledge_embeddings.document_id and t."embedding" is null;
  update "better_supabase"."knowledge_documents" x set
    "status" = case when v_remaining = 0 then 'ready' else x."status" end,
    "embedding_model" = v_effective_model,
    "updated_at" = now()
  where x."id" = set_knowledge_embeddings.document_id;
  return v_remaining;
end;
$$;
revoke execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_knowledge_embeddings"(uuid, jsonb, text) to service_role;

create or replace function "better_supabase"."fail_knowledge_document"(document_id uuid, error text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  update "better_supabase"."knowledge_documents" x set "status" = 'failed', "error" = left(fail_knowledge_document.error, 2000), "updated_at" = now()
  where x."id" = fail_knowledge_document.document_id
  returning true
$$;
revoke execute on function "better_supabase"."fail_knowledge_document"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_knowledge_document"(uuid, text) to service_role;

-- Documents waiting for embeddings, oldest first, for a drain without jobs.
create or replace function "better_supabase"."pending_knowledge_documents"(batch integer default 10)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x."id" order by x."updated_at"), '[]')
  from (
    select * from "better_supabase"."knowledge_documents" y where y."status" = 'pending'
    order by y."updated_at"
    limit least(greatest(pending_knowledge_documents.batch, 1), 1000)
  ) x
$$;
revoke execute on function "better_supabase"."pending_knowledge_documents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."pending_knowledge_documents"(integer) to service_role;

-- Clears the embeddings of a tenant's documents (all tenants when null)
-- that another model embedded, so the worker embeds them again.
create or replace function "better_supabase"."reembed_knowledge"(tenant uuid default null, model text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    update "better_supabase"."knowledge_documents" x set "status" = 'pending', "embedding_model" = reembed_knowledge.model, "updated_at" = now()
    where (reembed_knowledge.tenant is null or x."org_id" = reembed_knowledge.tenant)
      and (reembed_knowledge.model is null or x."embedding_model" is distinct from reembed_knowledge.model or exists (select 1 from "better_supabase"."knowledge_chunks" p where p."document_id" = x."id" and p."embedding" is not null and p."embedding_model" is distinct from reembed_knowledge.model))
      and x."chunk_count" > 0
    returning x."id"
  loop
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null where t."document_id" = v_id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."reembed_knowledge"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."reembed_knowledge"(uuid, text) to service_role;

-- Counts distinct documents with at least one stored vector, grouped by
-- embedding model.
create or replace function "better_supabase"."count_knowledge_embedded_by_model"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object('model', m.model, 'documents', m.documents) order by m.model nulls last),
    '[]'::jsonb
  )
  from (
    select coalesce(t."embedding_model", x."embedding_model") as model,
      count(distinct x."id")::integer as documents
    from "better_supabase"."knowledge_documents" x
    join "better_supabase"."knowledge_chunks" t on t."document_id" = x."id"
    where t."embedding" is not null
      and (count_knowledge_embedded_by_model.tenant is null or x."org_id" = count_knowledge_embedded_by_model.tenant)
    group by 1
  ) m
$$;
revoke execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."count_knowledge_embedded_by_model"(uuid) to service_role;

-- Clears stored vectors matching source_model (or not matching target_model
-- when source_model is null) in one transaction and returns { documents, chunks }.
-- Retries are no-ops because only chunks with stored vectors are updated.
create or replace function "better_supabase"."invalidate_knowledge_embeddings"(
  tenant uuid default null,
  source_model text default null,
  target_model text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_ids uuid[];
  v_id uuid;
  v_documents integer := 0;
  v_chunks integer := 0;
begin
  with cleared as (
    update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_model" = null, "embedding_hash" = null
    from "better_supabase"."knowledge_documents" x
    where t."document_id" = x."id"
      and t."embedding" is not null
      and (invalidate_knowledge_embeddings.tenant is null or x."org_id" = invalidate_knowledge_embeddings.tenant)
      and (
        (invalidate_knowledge_embeddings.source_model is not null and coalesce(t."embedding_model", x."embedding_model") = invalidate_knowledge_embeddings.source_model)
        or (invalidate_knowledge_embeddings.source_model is null and (invalidate_knowledge_embeddings.target_model is null or coalesce(t."embedding_model", x."embedding_model") is distinct from invalidate_knowledge_embeddings.target_model))
      )
    returning t."document_id" as document_id
  ),
  affected as (
    select distinct document_id from cleared
  ),
  updated as (
    update "better_supabase"."knowledge_documents" x set
      "status" = 'pending',
      "embedding_model" = invalidate_knowledge_embeddings.target_model,
      "updated_at" = now()
    from affected a
    where x."id" = a.document_id
    returning x."id" as id
  )
  select array(select id from updated), (select count(*)::integer from cleared)
  into v_ids, v_chunks;
  v_documents := coalesce(cardinality(v_ids), 0);
  return jsonb_build_object('documents', v_documents, 'chunks', v_chunks);
end;
$$;
revoke execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."invalidate_knowledge_embeddings"(uuid, text, text) to service_role;
-- When a document was last reviewed, by whom, and how often it should be.
create table "better_supabase"."knowledge_document_reviews" (
  "document_id" uuid primary key references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "org_id" uuid,
  "reviewed_at" timestamptz,
  "reviewed_by" uuid references auth.users (id) on delete set null,
  "review_every_days" integer constraint bsb_knowledge_document_reviews_review_every_days_check check ("review_every_days" >= 1 and "review_every_days" <= 3650),
  "created_at" timestamptz not null default now()
);
create index "knowledge_document_reviews_tenant_idx" on "better_supabase"."knowledge_document_reviews" ("org_id");
create index "knowledge_document_reviews_reviewed_by_idx" on "better_supabase"."knowledge_document_reviews" ("reviewed_by") where "reviewed_by" is not null;
alter table "better_supabase"."knowledge_document_reviews" enable row level security;
revoke all on "better_supabase"."knowledge_document_reviews" from public, anon, authenticated;
grant select on "better_supabase"."knowledge_document_reviews" to authenticated;
grant all on "better_supabase"."knowledge_document_reviews" to service_role;
create policy bsb_knowledge_document_reviews_read on "better_supabase"."knowledge_document_reviews"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"));

-- One vote per reader and document. A not helpful vote names a reason.
create table "better_supabase"."knowledge_feedback" (
  "document_id" uuid not null references "better_supabase"."knowledge_documents" ("id") on delete cascade,
  "org_id" uuid,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "helpful" boolean not null,
  "reason" text constraint bsb_knowledge_feedback_reason_check check ("reason" in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other')),
  "comment" text constraint bsb_knowledge_feedback_comment_check check (length("comment") <= 2000),
  "created_at" timestamptz not null default now(),
  primary key ("document_id", "user_id"),
  constraint bsb_knowledge_feedback_vote_check check ("helpful" or "reason" is not null)
);
create index "knowledge_feedback_tenant_idx" on "better_supabase"."knowledge_feedback" ("org_id");
create index "knowledge_feedback_user_idx" on "better_supabase"."knowledge_feedback" ("user_id");
alter table "better_supabase"."knowledge_feedback" enable row level security;
revoke all on "better_supabase"."knowledge_feedback" from public, anon, authenticated;
grant select, insert, update on "better_supabase"."knowledge_feedback" to authenticated;
grant all on "better_supabase"."knowledge_feedback" to service_role;
create policy bsb_knowledge_feedback_read on "better_supabase"."knowledge_feedback"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"));
create policy bsb_knowledge_feedback_insert on "better_supabase"."knowledge_feedback"
  for insert to authenticated
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));
create policy bsb_knowledge_feedback_update on "better_supabase"."knowledge_feedback"
  for update to authenticated
  using (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid())) and (select better_supabase.actor_may_write()))
  with check (("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id")) and (select better_supabase.actor_may_write()));

-- The signals the client scores a document on: its status and chunks, when it
-- was last reviewed and is next due, and the votes with their reasons. Runs as
-- the caller, so a document the caller cannot read is not found.
create or replace function "better_supabase"."knowledge_document_quality"(document_id uuid, default_days integer default 180)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select jsonb_build_object(
    'documentId', x."id",
    'title', x."title",
    'status', x."status",
    'chunkCount', x."chunk_count",
    'updatedAt', x."updated_at",
    'reviewedAt', rv."reviewed_at",
    'reviewEveryDays', coalesce(rv."review_every_days", knowledge_document_quality.default_days),
    'dueAt', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)),
    'stale', coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", knowledge_document_quality.default_days)) < now(),
    'helpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and v."helpful"),
    'notHelpful', (select count(*) from "better_supabase"."knowledge_feedback" v where v."document_id" = x."id" and not v."helpful"),
    'reasons', coalesce((
      select jsonb_object_agg(g.reason, g.n)
      from (
        select v."reason" as reason, count(*) as n
        from "better_supabase"."knowledge_feedback" v
        where v."document_id" = x."id" and not v."helpful"
        group by v."reason"
      ) g
    ), '{}'::jsonb)
  )
  into v_result
  from "better_supabase"."knowledge_documents" x
  left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
  where x."id" = knowledge_document_quality.document_id;

  if v_result is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  return v_result;
end;
$$;
revoke execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."knowledge_document_quality"(uuid, integer) to authenticated, service_role;

-- The caller's documents of a tenant that are past their review date, oldest
-- first. A document without its own interval uses default_days.
create or replace function "better_supabase"."stale_knowledge_documents"(tenant uuid, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'documentId', s.id,
    'title', s.title,
    'reviewedAt', s.reviewed_at,
    'dueAt', s.due_at
  ) order by s.due_at, s.id), '[]'::jsonb)
  from (
    select x."id" as id, x."title" as title, rv."reviewed_at" as reviewed_at,
      coalesce(rv."reviewed_at", x."updated_at") + make_interval(days => coalesce(rv."review_every_days", stale_knowledge_documents.default_days)) as due_at
    from "better_supabase"."knowledge_documents" x
    left join "better_supabase"."knowledge_document_reviews" rv on rv."document_id" = x."id"
    where x."org_id" = stale_knowledge_documents.tenant
  ) s
  where s.due_at < now();
$$;
revoke execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."stale_knowledge_documents"(uuid, integer) to authenticated, service_role;

-- Marks a document reviewed now, and optionally sets how often it should be.
-- The owner, a manager of the tenant or the service role may review.
-- @bsb-human-only
create or replace function "better_supabase"."review_knowledge_document"(document_id uuid, every_days integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc record;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select x."id" as id, x."org_id" as tenant, x."owner_id" as owner
  into v_doc
  from "better_supabase"."knowledge_documents" x
  where x."id" = review_knowledge_document.document_id;

  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;

  if v_doc.id is null then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.read'), false))) then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and coalesce(better_supabase.can('tenant', v_doc.tenant, 'knowledge.manage'), false))) then
    raise exception 'not allowed to review this knowledge document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  if review_knowledge_document.every_days is not null and review_knowledge_document.every_days not between 1 and 3650 then
    raise exception 'every_days is between 1 and 3650' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_document_reviews" ("document_id", "org_id", "reviewed_at", "reviewed_by", "review_every_days")
  values (v_doc.id, v_doc.tenant, now(), auth.uid(), review_knowledge_document.every_days)
  on conflict ("document_id") do update set
    "reviewed_at" = excluded."reviewed_at",
    "reviewed_by" = excluded."reviewed_by",
    "review_every_days" = coalesce(excluded."review_every_days", "better_supabase"."knowledge_document_reviews"."review_every_days");

  return "better_supabase"."knowledge_document_quality"(v_doc.id);
end;
$$;
revoke execute on function "better_supabase"."review_knowledge_document"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."review_knowledge_document"(uuid, integer) to authenticated, service_role;

-- Records the caller's vote on a document they can read, replacing an earlier
-- one. A not helpful vote needs a reason.
create or replace function "better_supabase"."rate_knowledge_document"(document_id uuid, helpful boolean, reason text default null, comment text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if auth.uid() is null then
    raise exception 'only a signed-in user can rate a document' using errcode = '42501', hint = 'KNOWLEDGE_FORBIDDEN';
  end if;

  select x."org_id" into v_tenant
  from "better_supabase"."knowledge_documents" x
  where x."id" = rate_knowledge_document.document_id;

  if not found then
    raise exception 'no such knowledge document' using errcode = 'P0002', hint = 'KNOWLEDGE_NOT_FOUND';
  end if;

  if not rate_knowledge_document.helpful and rate_knowledge_document.reason is null then
    raise exception 'a not helpful vote needs a reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  if rate_knowledge_document.reason is not null and rate_knowledge_document.reason not in ('outdated', 'incorrect', 'unclear', 'incomplete', 'not_relevant', 'other') then
    raise exception 'unknown reason' using errcode = '22023', hint = 'KNOWLEDGE_FEEDBACK_INVALID';
  end if;

  insert into "better_supabase"."knowledge_feedback" ("document_id", "org_id", "user_id", "helpful", "reason", "comment")
  values (
    rate_knowledge_document.document_id,
    v_tenant,
    auth.uid(),
    rate_knowledge_document.helpful,
    case when rate_knowledge_document.helpful then null else rate_knowledge_document.reason end,
    rate_knowledge_document.comment
  )
  on conflict ("document_id", "user_id") do update set
    "helpful" = excluded."helpful",
    "reason" = excluded."reason",
    "comment" = excluded."comment",
    "created_at" = now();

  return "better_supabase"."knowledge_document_quality"(rate_knowledge_document.document_id);
end;
$$;
revoke execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) from public, anon;
grant execute on function "better_supabase"."rate_knowledge_document"(uuid, boolean, text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_documents" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (("org_id" is null or case when "scope" = 'subject' then false else ("owner_id" = (select auth.uid()) or ("scope" in ('organization', 'agent') and "org_id" = any(array(select better_supabase.tenant_ids_with('knowledge.read')))) or "org_id" = any(array(select better_supabase.tenant_ids_with('knowledge.manage'))) or ("scope" = 'chat' and false)) end) and ("collection_id" is null or "better_supabase"."knowledge_collection_readable"("collection_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_documents" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_documents" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_documents" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_document_reviews" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_document_reviews"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_document_reviews" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_document_reviews" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_document_reviews" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_feedback" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_feedback" as restrictive
  for insert to public
  with check (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_feedback" as restrictive
  for update to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()))
  )
  with check (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_feedback"."user_id" = (select auth.uid()) and exists (select 1 from "better_supabase"."knowledge_documents" doc where doc."id" = "better_supabase"."knowledge_feedback"."document_id"))
  );
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_feedback" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."knowledge_collections" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."knowledge_collection_readable"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."knowledge_collections" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."knowledge_collections" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."knowledge_collections" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."knowledge_documents"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."knowledge_collections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What knowledge declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_knowledge"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"knowledge","level":3,"operations":{"read":"knowledge.read","write":"knowledge.write","manage":"knowledge.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_knowledge"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_knowledge"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_049_knowledge.sql
-- better-supabase module: knowledge
-- @bsb-block-data knowledge
-- @bsb-hash sha256:d9171447297f9e6ed108a4d70cedd38a4799e0559afcbd52a1956c99df13dd84
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
