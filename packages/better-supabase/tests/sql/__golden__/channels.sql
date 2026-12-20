-- ==== alone: schema supabase/schemas/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block channels@1 managed
-- @bsb-hash sha256:241ac307ffd8606d2832be37a8ba9936ea7ad4062c39299f35949ecd71cdefd2
-- Named conversations on the messaging core: public channels anyone in the tenant reads and joins, private ones for their members, each with a topic, a purpose and an optional linked record. Create, rename, join, leave and browse; messages, threads, typing and read markers come from messaging.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Channels: named conversations in a tenant, public (read by the tenant) or
-- private (read by their members), with a topic, a purpose and an optional
-- linked record. Messages, threads, typing and read markers come from the
-- messaging module; a channel's id is its conversation's id.

create table "better_supabase"."channels" (
  "id" uuid primary key references "better_supabase"."conversations" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_channels_name_check check ("name" ~ '^[a-z0-9][a-z0-9_-]{0,79}$'),
  "visibility" text not null default 'public' constraint bsb_channels_visibility_check check ("visibility" in ('public', 'private')),
  "topic" text constraint bsb_channels_topic_check check ("topic" is null or length("topic") <= 250),
  "purpose" text constraint bsb_channels_purpose_check check ("purpose" is null or length("purpose") <= 250),
  "subject_type" text,
  "subject_id" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_channels_check check (("subject_type" is null) = ("subject_id" is null))
);
create unique index channels_name_idx on "better_supabase"."channels" ("tenant_id", "name");
create index channels_subject_idx on "better_supabase"."channels" ("tenant_id", "subject_type", "subject_id") where "subject_type" is not null;
alter table "better_supabase"."channels" enable row level security;
revoke all on "better_supabase"."channels" from public, anon, authenticated;
grant select on "better_supabase"."channels" to authenticated;
grant all on "better_supabase"."channels" to service_role;

-- A channel is visible when its conversation is: a public one to the tenant,
-- a private one to its members.
create policy bsb_channels_read on "better_supabase"."channels"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"));


-- Creates a channel: a conversation of kind channel with a unique lowercase
-- name in the tenant. attrs: visibility ('public', read by the tenant, or
-- 'private', read by its members), topic, purpose, and subjectType and
-- subjectId to link it to a record. members joins others with the caller.
create or replace function "better_supabase"."create_channel"(tenant uuid, name text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := lower(trim(create_channel.name));
  v_visibility text := coalesce(create_channel.attrs ->> 'visibility', 'public');
  v_conv jsonb;
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_channel.tenant, 'channels.create'), false)) then
    raise exception 'not allowed to create channels here' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  if v_name is null or v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  if (nullif(create_channel.attrs ->> 'subjectType', '') is null) <> (nullif(create_channel.attrs ->> 'subjectId', '') is null) then
    raise exception 'a linked record needs subjectType and subjectId' using errcode = '22023', hint = 'CHANNELS_SUBJECT_INVALID';
  end if;
  if nullif(create_channel.attrs ->> 'subjectType', '') is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(create_channel.attrs ->> 'subjectType', create_channel.attrs ->> 'subjectId', 'read'), false)) then
    raise exception 'no such record you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if coalesce(null::text <> create_channel.tenant::text, false) then
    raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."channels" x where x."tenant_id" = create_channel.tenant and x."name" = v_name) then
    raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
  end if;
  v_conv := "better_supabase"."open_conversation"(
    create_channel.tenant,
    'channel',
    jsonb_build_object('title', v_name, 'access', case v_visibility when 'public' then 'tenant' else 'members' end),
    create_channel.members
  );
  begin
    insert into "better_supabase"."channels" ("id", "tenant_id", "name", "visibility", "topic", "purpose", "subject_type", "subject_id", "created_by")
    values ((v_conv ->> 'id')::uuid, create_channel.tenant, v_name, v_visibility,
      nullif(trim(create_channel.attrs ->> 'topic'), ''), nullif(trim(create_channel.attrs ->> 'purpose'), ''),
      nullif(create_channel.attrs ->> 'subjectType', ''), nullif(create_channel.attrs ->> 'subjectId', ''), auth.uid())
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  null;
  select * into v_c from "better_supabase"."conversations" c where c."id" = v_ch."id";
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Renames a channel or changes its topic, purpose or visibility: whoever
-- holds the manage key, or the channel's owner. A key left out of attrs keeps
-- its value; null clears topic and purpose.
create or replace function "better_supabase"."update_channel"(channel uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
  v_name text;
  v_visibility text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_ch from "better_supabase"."channels" x where x."id" = update_channel.channel;
  if not found or not "better_supabase"."can_conversation"(v_ch."id", 'read') then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_ch."tenant_id", 'channels.manage'), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_ch."id" and k."user_id" = auth.uid() and k."role" = 'owner'))) then
    raise exception 'not allowed to change this channel' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  v_name := coalesce(lower(trim(update_channel.attrs ->> 'name')), v_ch."name");
  if v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  v_visibility := coalesce(update_channel.attrs ->> 'visibility', v_ch."visibility"::text);
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  begin
    update "better_supabase"."channels" x set
      "name" = v_name,
      "visibility" = v_visibility,
      "topic" = case when update_channel.attrs ? 'topic' then nullif(trim(update_channel.attrs ->> 'topic'), '') else x."topic" end,
      "purpose" = case when update_channel.attrs ? 'purpose' then nullif(trim(update_channel.attrs ->> 'purpose'), '') else x."purpose" end,
      "updated_at" = now()
    where x."id" = v_ch."id"
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  update "better_supabase"."conversations" c set
    "title" = v_name,
    "access" = case v_visibility when 'public' then 'tenant' else 'members' end,
    "updated_at" = now()
  where c."id" = v_ch."id"
  returning * into v_c;
  null;
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."update_channel"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_channel"(uuid, jsonb) to authenticated, service_role;

-- The caller joins a public channel; true when they are a member after it.
create or replace function "better_supabase"."join_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = join_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  perform "better_supabase"."create_conversation_members"(join_channel.channel, array[auth.uid()]);
  return true;
end;
$$;
revoke execute on function "better_supabase"."join_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."join_channel"(uuid) to authenticated, service_role;

-- The caller leaves a channel; false when they weren't a member.
create or replace function "better_supabase"."leave_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = leave_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."delete_conversation_member"(leave_channel.channel, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."leave_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."leave_channel"(uuid) to authenticated, service_role;

-- Adds members to a channel; returns how many joined. The messaging rules
-- apply: members add others to a private channel, a moderator adds anyone.
create or replace function "better_supabase"."invite_to_channel"(channel uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = invite_to_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."create_conversation_members"(invite_to_channel.channel, invite_to_channel.users);
end;
$$;
revoke execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) to authenticated, service_role;

-- Archives a channel (read-only from then on) or restores it: its owner or a
-- moderator, as messaging decides.
create or replace function "better_supabase"."archive_channel"(channel uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = archive_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."archive_conversation"(archive_channel.channel, archive_channel.archived);
end;
$$;
revoke execute on function "better_supabase"."archive_channel"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_channel"(uuid, boolean) to authenticated, service_role;

-- The tenant's channels by name: the caller's, or with browse every channel
-- they can see (public ones and the private ones they are in). Archived
-- channels only with include_archived.
create or replace function "better_supabase"."list_channels"(tenant uuid, browse boolean default false, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = list_channels.tenant
    and (list_channels.include_archived or c."archived_at" is null)
    and (list_channels.browse or exists (
      select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()
    ))
$$;
revoke execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) from public, anon;
grant execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) to authenticated, service_role;

-- The tenant's channels as a keyset page (ADR 1077), by name. filters is
-- { browse (true reads every channel the caller can see, not only theirs),
-- includeArchived, visibility (a value or a list), search (name, topic,
-- purpose), sort (name, createdAt, lastMessageAt), direction, facet, count,
-- limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_channels"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_channels.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility') then
      raise exception 'facet is one of visibility' using errcode = '22023', hint = 'CHANNEL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text end) as v
      from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
      select 1 from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastMessageAt') then
    raise exception 'sort is one of name, createdAt, lastMessageAt' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (
          coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_channels"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_channels"(uuid, jsonb) to authenticated, service_role;

-- One channel by id, or null when the caller can't see it.
create or replace function "better_supabase"."get_channel"(channel uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."id" = get_channel.channel
$$;
revoke execute on function "better_supabase"."get_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."get_channel"(uuid) to authenticated, service_role;

-- One channel by its name in the tenant, or null.
create or replace function "better_supabase"."find_channel"(tenant uuid, name text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = find_channel.tenant and x."name" = lower(trim(find_channel.name))
$$;
revoke execute on function "better_supabase"."find_channel"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_channel"(uuid, text) to authenticated, service_role;

-- The channels linked to a record that the caller can see, by name.
create or replace function "better_supabase"."channels_for_record"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."subject_type" = channels_for_record.subject_type and x."subject_id" = channels_for_record.subject_id
$$;
revoke execute on function "better_supabase"."channels_for_record"(text, text) from public, anon;
grant execute on function "better_supabase"."channels_for_record"(text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."channels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."channels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."channels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."channels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."channels"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block-data channels
-- @bsb-hash sha256:235ba24a4cb73e5c97210335a1509205dbcc924ac9a205f879979dbcb86375c2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('channels', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block channels@1 managed
-- @bsb-hash sha256:68828b2404bc4ec758c303a767dd6925d1586e8cfa8c12006c074bc407e26292
-- Named conversations on the messaging core: public channels anyone in the tenant reads and joins, private ones for their members, each with a topic, a purpose and an optional linked record. Create, rename, join, leave and browse; messages, threads, typing and read markers come from messaging.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Channels: named conversations in a tenant, public (read by the tenant) or
-- private (read by their members), with a topic, a purpose and an optional
-- linked record. Messages, threads, typing and read markers come from the
-- messaging module; a channel's id is its conversation's id.

create table "better_supabase"."channels" (
  "id" uuid primary key references "better_supabase"."conversations" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_channels_name_check check ("name" ~ '^[a-z0-9][a-z0-9_-]{0,79}$'),
  "visibility" text not null default 'public' constraint bsb_channels_visibility_check check ("visibility" in ('public', 'private')),
  "topic" text constraint bsb_channels_topic_check check ("topic" is null or length("topic") <= 250),
  "purpose" text constraint bsb_channels_purpose_check check ("purpose" is null or length("purpose") <= 250),
  "subject_type" text,
  "subject_id" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_channels_check check (("subject_type" is null) = ("subject_id" is null))
);
create unique index channels_name_idx on "better_supabase"."channels" ("tenant_id", "name");
create index channels_subject_idx on "better_supabase"."channels" ("tenant_id", "subject_type", "subject_id") where "subject_type" is not null;
alter table "better_supabase"."channels" enable row level security;
revoke all on "better_supabase"."channels" from public, anon, authenticated;
grant select on "better_supabase"."channels" to authenticated;
grant all on "better_supabase"."channels" to service_role;

-- A channel is visible when its conversation is: a public one to the tenant,
-- a private one to its members.
create policy bsb_channels_read on "better_supabase"."channels"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"));


-- Creates a channel: a conversation of kind channel with a unique lowercase
-- name in the tenant. attrs: visibility ('public', read by the tenant, or
-- 'private', read by its members), topic, purpose, and subjectType and
-- subjectId to link it to a record. members joins others with the caller.
create or replace function "better_supabase"."create_channel"(tenant uuid, name text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := lower(trim(create_channel.name));
  v_visibility text := coalesce(create_channel.attrs ->> 'visibility', 'public');
  v_conv jsonb;
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_channel.tenant, 'channels.create'), false)) then
    raise exception 'not allowed to create channels here' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  if v_name is null or v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  if (nullif(create_channel.attrs ->> 'subjectType', '') is null) <> (nullif(create_channel.attrs ->> 'subjectId', '') is null) then
    raise exception 'a linked record needs subjectType and subjectId' using errcode = '22023', hint = 'CHANNELS_SUBJECT_INVALID';
  end if;
  if nullif(create_channel.attrs ->> 'subjectType', '') is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(create_channel.attrs ->> 'subjectType', create_channel.attrs ->> 'subjectId', 'read'), false)) then
    raise exception 'no such record you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if coalesce(null::text <> create_channel.tenant::text, false) then
    raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."channels" x where x."tenant_id" = create_channel.tenant and x."name" = v_name) then
    raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
  end if;
  v_conv := "better_supabase"."open_conversation"(
    create_channel.tenant,
    'channel',
    jsonb_build_object('title', v_name, 'access', case v_visibility when 'public' then 'tenant' else 'members' end),
    create_channel.members
  );
  begin
    insert into "better_supabase"."channels" ("id", "tenant_id", "name", "visibility", "topic", "purpose", "subject_type", "subject_id", "created_by")
    values ((v_conv ->> 'id')::uuid, create_channel.tenant, v_name, v_visibility,
      nullif(trim(create_channel.attrs ->> 'topic'), ''), nullif(trim(create_channel.attrs ->> 'purpose'), ''),
      nullif(create_channel.attrs ->> 'subjectType', ''), nullif(create_channel.attrs ->> 'subjectId', ''), auth.uid())
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  perform "better_supabase".emit_event(
    'channel.created',
    jsonb_build_object('organizationId', v_ch."tenant_id"::text, 'channelId', v_ch."id", 'name', v_ch."name", 'visibility', v_ch."visibility", 'recordType', v_ch."subject_type", 'recordId', v_ch."subject_id", 'subjectType', 'channel', 'subjectId', v_ch."id"::text),
    'channels/' || v_ch."id"::text,
    (v_ch."tenant_id"::text)::text,
    null,
    'better-supabase/channels'
  );
  perform better_supabase.audit_event(
    event_type => 'channel.created',
    category => 'configuration',
    target_type => 'channel',
    record_id => v_ch."id"::text,
    target_label => v_ch."name",
    tenant => (v_ch."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_ch."tenant_id"::text, 'channelId', v_ch."id", 'name', v_ch."name", 'visibility', v_ch."visibility", 'recordType', v_ch."subject_type", 'recordId', v_ch."subject_id", 'subjectType', 'channel', 'subjectId', v_ch."id"::text)
  );
  select * into v_c from "better_supabase"."conversations" c where c."id" = v_ch."id";
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Renames a channel or changes its topic, purpose or visibility: whoever
-- holds the manage key, or the channel's owner. A key left out of attrs keeps
-- its value; null clears topic and purpose.
create or replace function "better_supabase"."update_channel"(channel uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
  v_name text;
  v_visibility text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_ch from "better_supabase"."channels" x where x."id" = update_channel.channel;
  if not found or not "better_supabase"."can_conversation"(v_ch."id", 'read') then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_ch."tenant_id", 'channels.manage'), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_ch."id" and k."user_id" = auth.uid() and k."role" = 'owner'))) then
    raise exception 'not allowed to change this channel' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  v_name := coalesce(lower(trim(update_channel.attrs ->> 'name')), v_ch."name");
  if v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  v_visibility := coalesce(update_channel.attrs ->> 'visibility', v_ch."visibility"::text);
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  begin
    update "better_supabase"."channels" x set
      "name" = v_name,
      "visibility" = v_visibility,
      "topic" = case when update_channel.attrs ? 'topic' then nullif(trim(update_channel.attrs ->> 'topic'), '') else x."topic" end,
      "purpose" = case when update_channel.attrs ? 'purpose' then nullif(trim(update_channel.attrs ->> 'purpose'), '') else x."purpose" end,
      "updated_at" = now()
    where x."id" = v_ch."id"
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  update "better_supabase"."conversations" c set
    "title" = v_name,
    "access" = case v_visibility when 'public' then 'tenant' else 'members' end,
    "updated_at" = now()
  where c."id" = v_ch."id"
  returning * into v_c;
  perform "better_supabase".emit_event(
    'channel.updated',
    jsonb_build_object('organizationId', v_ch."tenant_id"::text, 'channelId', v_ch."id", 'name', v_ch."name", 'visibility', v_ch."visibility", 'recordType', v_ch."subject_type", 'recordId', v_ch."subject_id", 'subjectType', 'channel', 'subjectId', v_ch."id"::text),
    'channels/' || v_ch."id"::text,
    (v_ch."tenant_id"::text)::text,
    null,
    'better-supabase/channels'
  );
  perform better_supabase.audit_event(
    event_type => 'channel.updated',
    category => 'configuration',
    target_type => 'channel',
    record_id => v_ch."id"::text,
    target_label => v_ch."name",
    tenant => (v_ch."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_ch."tenant_id"::text, 'channelId', v_ch."id", 'name', v_ch."name", 'visibility', v_ch."visibility", 'recordType', v_ch."subject_type", 'recordId', v_ch."subject_id", 'subjectType', 'channel', 'subjectId', v_ch."id"::text)
  );
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."update_channel"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_channel"(uuid, jsonb) to authenticated, service_role;

-- The caller joins a public channel; true when they are a member after it.
create or replace function "better_supabase"."join_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = join_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  perform "better_supabase"."create_conversation_members"(join_channel.channel, array[auth.uid()]);
  return true;
end;
$$;
revoke execute on function "better_supabase"."join_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."join_channel"(uuid) to authenticated, service_role;

-- The caller leaves a channel; false when they weren't a member.
create or replace function "better_supabase"."leave_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = leave_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."delete_conversation_member"(leave_channel.channel, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."leave_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."leave_channel"(uuid) to authenticated, service_role;

-- Adds members to a channel; returns how many joined. The messaging rules
-- apply: members add others to a private channel, a moderator adds anyone.
create or replace function "better_supabase"."invite_to_channel"(channel uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = invite_to_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."create_conversation_members"(invite_to_channel.channel, invite_to_channel.users);
end;
$$;
revoke execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) to authenticated, service_role;

-- Archives a channel (read-only from then on) or restores it: its owner or a
-- moderator, as messaging decides.
create or replace function "better_supabase"."archive_channel"(channel uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = archive_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."archive_conversation"(archive_channel.channel, archive_channel.archived);
end;
$$;
revoke execute on function "better_supabase"."archive_channel"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_channel"(uuid, boolean) to authenticated, service_role;

-- The tenant's channels by name: the caller's, or with browse every channel
-- they can see (public ones and the private ones they are in). Archived
-- channels only with include_archived.
create or replace function "better_supabase"."list_channels"(tenant uuid, browse boolean default false, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = list_channels.tenant
    and (list_channels.include_archived or c."archived_at" is null)
    and (list_channels.browse or exists (
      select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()
    ))
$$;
revoke execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) from public, anon;
grant execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) to authenticated, service_role;

-- The tenant's channels as a keyset page (ADR 1077), by name. filters is
-- { browse (true reads every channel the caller can see, not only theirs),
-- includeArchived, visibility (a value or a list), search (name, topic,
-- purpose), sort (name, createdAt, lastMessageAt), direction, facet, count,
-- limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_channels"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_channels.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility') then
      raise exception 'facet is one of visibility' using errcode = '22023', hint = 'CHANNEL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text end) as v
      from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
      select 1 from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastMessageAt') then
    raise exception 'sort is one of name, createdAt, lastMessageAt' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (
          coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_channels"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_channels"(uuid, jsonb) to authenticated, service_role;

-- One channel by id, or null when the caller can't see it.
create or replace function "better_supabase"."get_channel"(channel uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."id" = get_channel.channel
$$;
revoke execute on function "better_supabase"."get_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."get_channel"(uuid) to authenticated, service_role;

-- One channel by its name in the tenant, or null.
create or replace function "better_supabase"."find_channel"(tenant uuid, name text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = find_channel.tenant and x."name" = lower(trim(find_channel.name))
$$;
revoke execute on function "better_supabase"."find_channel"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_channel"(uuid, text) to authenticated, service_role;

-- The channels linked to a record that the caller can see, by name.
create or replace function "better_supabase"."channels_for_record"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."subject_type" = channels_for_record.subject_type and x."subject_id" = channels_for_record.subject_id
$$;
revoke execute on function "better_supabase"."channels_for_record"(text, text) from public, anon;
grant execute on function "better_supabase"."channels_for_record"(text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."channels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."channels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."channels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."channels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."channels"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.channels deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"channel","event_prefix":"channel"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block-data channels
-- @bsb-hash sha256:235ba24a4cb73e5c97210335a1509205dbcc924ac9a205f879979dbcb86375c2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('channels', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block channels@1 managed
-- @bsb-hash sha256:ecdb6555b01fc1dc55e1181404d72320256f07b3981a656fde7d23fa9c57008a
-- Named conversations on the messaging core: public channels anyone in the tenant reads and joins, private ones for their members, each with a topic, a purpose and an optional linked record. Create, rename, join, leave and browse; messages, threads, typing and read markers come from messaging.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Channels: named conversations in a tenant, public (read by the tenant) or
-- private (read by their members), with a topic, a purpose and an optional
-- linked record. Messages, threads, typing and read markers come from the
-- messaging module; a channel's id is its conversation's id.

create table "app_private"."channels" (
  "id" uuid primary key references "better_supabase"."conversations" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_channels_name_check check ("name" ~ '^[a-z0-9][a-z0-9_-]{0,79}$'),
  "visibility" text not null default 'public' constraint bsb_channels_visibility_check check ("visibility" in ('public', 'private')),
  "topic" text constraint bsb_channels_topic_check check ("topic" is null or length("topic") <= 250),
  "purpose" text constraint bsb_channels_purpose_check check ("purpose" is null or length("purpose") <= 250),
  "subject_type" text,
  "subject_id" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_channels_check check (("subject_type" is null) = ("subject_id" is null))
);
create unique index channels_name_idx on "app_private"."channels" ("tenant_id", "name");
create index channels_subject_idx on "app_private"."channels" ("tenant_id", "subject_type", "subject_id") where "subject_type" is not null;
alter table "app_private"."channels" enable row level security;
revoke all on "app_private"."channels" from public, anon, authenticated;
grant select on "app_private"."channels" to authenticated;
grant all on "app_private"."channels" to service_role;

-- A channel is visible when its conversation is: a public one to the tenant,
-- a private one to its members.
create policy bsb_channels_read on "app_private"."channels"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "app_private"."channels"."id"));


-- Creates a channel: a conversation of kind channel with a unique lowercase
-- name in the tenant. attrs: visibility ('public', read by the tenant, or
-- 'private', read by its members), topic, purpose, and subjectType and
-- subjectId to link it to a record. members joins others with the caller.
create or replace function "app_private"."create_channel"(tenant uuid, name text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := lower(trim(create_channel.name));
  v_visibility text := coalesce(create_channel.attrs ->> 'visibility', 'public');
  v_conv jsonb;
  v_ch "app_private"."channels";
  v_c "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_channel.tenant, 'channels.create'), false)) then
    raise exception 'not allowed to create channels here' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  if v_name is null or v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  if (nullif(create_channel.attrs ->> 'subjectType', '') is null) <> (nullif(create_channel.attrs ->> 'subjectId', '') is null) then
    raise exception 'a linked record needs subjectType and subjectId' using errcode = '22023', hint = 'CHANNELS_SUBJECT_INVALID';
  end if;
  if nullif(create_channel.attrs ->> 'subjectType', '') is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(create_channel.attrs ->> 'subjectType', create_channel.attrs ->> 'subjectId', 'read'), false)) then
    raise exception 'no such record you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if coalesce(null::text <> create_channel.tenant::text, false) then
    raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if exists (select 1 from "app_private"."channels" x where x."tenant_id" = create_channel.tenant and x."name" = v_name) then
    raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
  end if;
  v_conv := "better_supabase"."open_conversation"(
    create_channel.tenant,
    'channel',
    jsonb_build_object('title', v_name, 'access', case v_visibility when 'public' then 'tenant' else 'members' end),
    create_channel.members
  );
  begin
    insert into "app_private"."channels" ("id", "tenant_id", "name", "visibility", "topic", "purpose", "subject_type", "subject_id", "created_by")
    values ((v_conv ->> 'id')::uuid, create_channel.tenant, v_name, v_visibility,
      nullif(trim(create_channel.attrs ->> 'topic'), ''), nullif(trim(create_channel.attrs ->> 'purpose'), ''),
      nullif(create_channel.attrs ->> 'subjectType', ''), nullif(create_channel.attrs ->> 'subjectId', ''), auth.uid())
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  null;
  select * into v_c from "better_supabase"."conversations" c where c."id" = v_ch."id";
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "app_private"."create_channel"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "app_private"."create_channel"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Renames a channel or changes its topic, purpose or visibility: whoever
-- holds the manage key, or the channel's owner. A key left out of attrs keeps
-- its value; null clears topic and purpose.
create or replace function "app_private"."update_channel"(channel uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ch "app_private"."channels";
  v_c "better_supabase"."conversations";
  v_name text;
  v_visibility text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_ch from "app_private"."channels" x where x."id" = update_channel.channel;
  if not found or not "better_supabase"."can_conversation"(v_ch."id", 'read') then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_ch."tenant_id", 'channels.manage'), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_ch."id" and k."user_id" = auth.uid() and k."role" = 'owner'))) then
    raise exception 'not allowed to change this channel' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  v_name := coalesce(lower(trim(update_channel.attrs ->> 'name')), v_ch."name");
  if v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  v_visibility := coalesce(update_channel.attrs ->> 'visibility', v_ch."visibility"::text);
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  begin
    update "app_private"."channels" x set
      "name" = v_name,
      "visibility" = v_visibility,
      "topic" = case when update_channel.attrs ? 'topic' then nullif(trim(update_channel.attrs ->> 'topic'), '') else x."topic" end,
      "purpose" = case when update_channel.attrs ? 'purpose' then nullif(trim(update_channel.attrs ->> 'purpose'), '') else x."purpose" end,
      "updated_at" = now()
    where x."id" = v_ch."id"
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  update "better_supabase"."conversations" c set
    "title" = v_name,
    "access" = case v_visibility when 'public' then 'tenant' else 'members' end,
    "updated_at" = now()
  where c."id" = v_ch."id"
  returning * into v_c;
  null;
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "app_private"."update_channel"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."update_channel"(uuid, jsonb) to authenticated, service_role;

-- The caller joins a public channel; true when they are a member after it.
create or replace function "app_private"."join_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "app_private"."channels" x where x."id" = join_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  perform "better_supabase"."create_conversation_members"(join_channel.channel, array[auth.uid()]);
  return true;
end;
$$;
revoke execute on function "app_private"."join_channel"(uuid) from public, anon;
grant execute on function "app_private"."join_channel"(uuid) to authenticated, service_role;

-- The caller leaves a channel; false when they weren't a member.
create or replace function "app_private"."leave_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "app_private"."channels" x where x."id" = leave_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."delete_conversation_member"(leave_channel.channel, auth.uid());
end;
$$;
revoke execute on function "app_private"."leave_channel"(uuid) from public, anon;
grant execute on function "app_private"."leave_channel"(uuid) to authenticated, service_role;

-- Adds members to a channel; returns how many joined. The messaging rules
-- apply: members add others to a private channel, a moderator adds anyone.
create or replace function "app_private"."invite_to_channel"(channel uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "app_private"."channels" x where x."id" = invite_to_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."create_conversation_members"(invite_to_channel.channel, invite_to_channel.users);
end;
$$;
revoke execute on function "app_private"."invite_to_channel"(uuid, uuid[]) from public, anon;
grant execute on function "app_private"."invite_to_channel"(uuid, uuid[]) to authenticated, service_role;

-- Archives a channel (read-only from then on) or restores it: its owner or a
-- moderator, as messaging decides.
create or replace function "app_private"."archive_channel"(channel uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "app_private"."channels" x where x."id" = archive_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."archive_conversation"(archive_channel.channel, archive_channel.archived);
end;
$$;
revoke execute on function "app_private"."archive_channel"(uuid, boolean) from public, anon;
grant execute on function "app_private"."archive_channel"(uuid, boolean) to authenticated, service_role;

-- The tenant's channels by name: the caller's, or with browse every channel
-- they can see (public ones and the private ones they are in). Archived
-- channels only with include_archived.
create or replace function "app_private"."list_channels"(tenant uuid, browse boolean default false, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "app_private"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = list_channels.tenant
    and (list_channels.include_archived or c."archived_at" is null)
    and (list_channels.browse or exists (
      select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()
    ))
$$;
revoke execute on function "app_private"."list_channels"(uuid, boolean, boolean) from public, anon;
grant execute on function "app_private"."list_channels"(uuid, boolean, boolean) to authenticated, service_role;

-- The tenant's channels as a keyset page (ADR 1077), by name. filters is
-- { browse (true reads every channel the caller can see, not only theirs),
-- includeArchived, visibility (a value or a list), search (name, topic,
-- purpose), sort (name, createdAt, lastMessageAt), direction, facet, count,
-- limit, after, paged, total, totalCap }.
create or replace function "app_private"."page_channels"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_channels.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility') then
      raise exception 'facet is one of visibility' using errcode = '22023', hint = 'CHANNEL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text end) as v
      from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
      select 1 from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastMessageAt') then
    raise exception 'sort is one of name, createdAt, lastMessageAt' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (
          coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_channels"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_channels"(uuid, jsonb) to authenticated, service_role;

-- One channel by id, or null when the caller can't see it.
create or replace function "app_private"."get_channel"(channel uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "app_private"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."id" = get_channel.channel
$$;
revoke execute on function "app_private"."get_channel"(uuid) from public, anon;
grant execute on function "app_private"."get_channel"(uuid) to authenticated, service_role;

-- One channel by its name in the tenant, or null.
create or replace function "app_private"."find_channel"(tenant uuid, name text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "app_private"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = find_channel.tenant and x."name" = lower(trim(find_channel.name))
$$;
revoke execute on function "app_private"."find_channel"(uuid, text) from public, anon;
grant execute on function "app_private"."find_channel"(uuid, text) to authenticated, service_role;

-- The channels linked to a record that the caller can see, by name.
create or replace function "app_private"."channels_for_record"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "app_private"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."subject_type" = channels_for_record.subject_type and x."subject_id" = channels_for_record.subject_id
$$;
revoke execute on function "app_private"."channels_for_record"(text, text) from public, anon;
grant execute on function "app_private"."channels_for_record"(text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."channels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "app_private"."channels"."id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."channels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."channels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."channels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."channels"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block-data channels
-- @bsb-hash sha256:235ba24a4cb73e5c97210335a1509205dbcc924ac9a205f879979dbcb86375c2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('channels', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block channels@1 managed
-- @bsb-hash sha256:05968e30ed5106deb7cab87a85c597755e7bf5e298251e0cd2cd9b8cbdc85ad0
-- Named conversations on the messaging core: public channels anyone in the tenant reads and joins, private ones for their members, each with a topic, a purpose and an optional linked record. Create, rename, join, leave and browse; messages, threads, typing and read markers come from messaging.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Channels: named conversations in a tenant, public (read by the tenant) or
-- private (read by their members), with a topic, a purpose and an optional
-- linked record. Messages, threads, typing and read markers come from the
-- messaging module; a channel's id is its conversation's id.

create table "better_supabase"."channels" (
  "id" uuid primary key references "better_supabase"."conversations" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_channels_name_check check ("name" ~ '^[a-z0-9][a-z0-9_-]{0,79}$'),
  "visibility" text not null default 'public' constraint bsb_channels_visibility_check check ("visibility" in ('public', 'private')),
  "topic" text constraint bsb_channels_topic_check check ("topic" is null or length("topic") <= 250),
  "purpose" text constraint bsb_channels_purpose_check check ("purpose" is null or length("purpose") <= 250),
  "subject_type" text,
  "subject_id" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_channels_check check (("subject_type" is null) = ("subject_id" is null))
);
create unique index channels_name_idx on "better_supabase"."channels" ("tenant_id", "name");
create index channels_subject_idx on "better_supabase"."channels" ("tenant_id", "subject_type", "subject_id") where "subject_type" is not null;
alter table "better_supabase"."channels" enable row level security;
revoke all on "better_supabase"."channels" from public, anon, authenticated;
grant select on "better_supabase"."channels" to authenticated;
grant all on "better_supabase"."channels" to service_role;

-- A channel is visible when its conversation is: a public one to the tenant,
-- a private one to its members.
create policy bsb_channels_read on "better_supabase"."channels"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"));


-- Creates a channel: a conversation of kind channel with a unique lowercase
-- name in the tenant. attrs: visibility ('public', read by the tenant, or
-- 'private', read by its members), topic, purpose, and subjectType and
-- subjectId to link it to a record. members joins others with the caller.
create or replace function "better_supabase"."create_channel"(tenant uuid, name text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := lower(trim(create_channel.name));
  v_visibility text := coalesce(create_channel.attrs ->> 'visibility', 'public');
  v_conv jsonb;
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_channel.tenant, 'channels.create'), false)) then
    raise exception 'not allowed to create channels here' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  if v_name is null or v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  if (nullif(create_channel.attrs ->> 'subjectType', '') is null) <> (nullif(create_channel.attrs ->> 'subjectId', '') is null) then
    raise exception 'a linked record needs subjectType and subjectId' using errcode = '22023', hint = 'CHANNELS_SUBJECT_INVALID';
  end if;
  if nullif(create_channel.attrs ->> 'subjectType', '') is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(create_channel.attrs ->> 'subjectType', create_channel.attrs ->> 'subjectId', 'read'), false)) then
    raise exception 'no such record you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if coalesce(null::text <> create_channel.tenant::text, false) then
    raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."channels" x where x."tenant_id" = create_channel.tenant and x."name" = v_name) then
    raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
  end if;
  v_conv := "better_supabase"."open_conversation"(
    create_channel.tenant,
    'channel',
    jsonb_build_object('title', v_name, 'access', case v_visibility when 'public' then 'tenant' else 'members' end),
    create_channel.members
  );
  begin
    insert into "better_supabase"."channels" ("id", "tenant_id", "name", "visibility", "topic", "purpose", "subject_type", "subject_id", "created_by")
    values ((v_conv ->> 'id')::uuid, create_channel.tenant, v_name, v_visibility,
      nullif(trim(create_channel.attrs ->> 'topic'), ''), nullif(trim(create_channel.attrs ->> 'purpose'), ''),
      nullif(create_channel.attrs ->> 'subjectType', ''), nullif(create_channel.attrs ->> 'subjectId', ''), auth.uid())
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  null;
  select * into v_c from "better_supabase"."conversations" c where c."id" = v_ch."id";
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Renames a channel or changes its topic, purpose or visibility: whoever
-- holds the manage key, or the channel's owner. A key left out of attrs keeps
-- its value; null clears topic and purpose.
create or replace function "better_supabase"."update_channel"(channel uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
  v_name text;
  v_visibility text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_ch from "better_supabase"."channels" x where x."id" = update_channel.channel;
  if not found or not "better_supabase"."can_conversation"(v_ch."id", 'read') then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_ch."tenant_id", 'channels.manage'), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_ch."id" and k."user_id" = auth.uid() and k."role" = 'owner'))) then
    raise exception 'not allowed to change this channel' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  v_name := coalesce(lower(trim(update_channel.attrs ->> 'name')), v_ch."name");
  if v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  v_visibility := coalesce(update_channel.attrs ->> 'visibility', v_ch."visibility"::text);
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  begin
    update "better_supabase"."channels" x set
      "name" = v_name,
      "visibility" = v_visibility,
      "topic" = case when update_channel.attrs ? 'topic' then nullif(trim(update_channel.attrs ->> 'topic'), '') else x."topic" end,
      "purpose" = case when update_channel.attrs ? 'purpose' then nullif(trim(update_channel.attrs ->> 'purpose'), '') else x."purpose" end,
      "updated_at" = now()
    where x."id" = v_ch."id"
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  update "better_supabase"."conversations" c set
    "title" = v_name,
    "access" = case v_visibility when 'public' then 'tenant' else 'members' end,
    "updated_at" = now()
  where c."id" = v_ch."id"
  returning * into v_c;
  null;
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."update_channel"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_channel"(uuid, jsonb) to authenticated, service_role;

-- The caller joins a public channel; true when they are a member after it.
create or replace function "better_supabase"."join_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = join_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  perform "better_supabase"."create_conversation_members"(join_channel.channel, array[auth.uid()]);
  return true;
end;
$$;
revoke execute on function "better_supabase"."join_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."join_channel"(uuid) to authenticated, service_role;

-- The caller leaves a channel; false when they weren't a member.
create or replace function "better_supabase"."leave_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = leave_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."delete_conversation_member"(leave_channel.channel, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."leave_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."leave_channel"(uuid) to authenticated, service_role;

-- Adds members to a channel; returns how many joined. The messaging rules
-- apply: members add others to a private channel, a moderator adds anyone.
create or replace function "better_supabase"."invite_to_channel"(channel uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = invite_to_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."create_conversation_members"(invite_to_channel.channel, invite_to_channel.users);
end;
$$;
revoke execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) to authenticated, service_role;

-- Archives a channel (read-only from then on) or restores it: its owner or a
-- moderator, as messaging decides.
create or replace function "better_supabase"."archive_channel"(channel uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = archive_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."archive_conversation"(archive_channel.channel, archive_channel.archived);
end;
$$;
revoke execute on function "better_supabase"."archive_channel"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_channel"(uuid, boolean) to authenticated, service_role;

-- The tenant's channels by name: the caller's, or with browse every channel
-- they can see (public ones and the private ones they are in). Archived
-- channels only with include_archived.
create or replace function "better_supabase"."list_channels"(tenant uuid, browse boolean default false, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = list_channels.tenant
    and (list_channels.include_archived or c."archived_at" is null)
    and (list_channels.browse or exists (
      select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()
    ))
$$;
revoke execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) from public, anon;
grant execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) to authenticated, service_role;

-- The tenant's channels as a keyset page (ADR 1077), by name. filters is
-- { browse (true reads every channel the caller can see, not only theirs),
-- includeArchived, visibility (a value or a list), search (name, topic,
-- purpose), sort (name, createdAt, lastMessageAt), direction, facet, count,
-- limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_channels"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_channels.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility') then
      raise exception 'facet is one of visibility' using errcode = '22023', hint = 'CHANNEL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text end) as v
      from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
      select 1 from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastMessageAt') then
    raise exception 'sort is one of name, createdAt, lastMessageAt' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (
          coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_channels"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_channels"(uuid, jsonb) to authenticated, service_role;

-- One channel by id, or null when the caller can't see it.
create or replace function "better_supabase"."get_channel"(channel uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."id" = get_channel.channel
$$;
revoke execute on function "better_supabase"."get_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."get_channel"(uuid) to authenticated, service_role;

-- One channel by its name in the tenant, or null.
create or replace function "better_supabase"."find_channel"(tenant uuid, name text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = find_channel.tenant and x."name" = lower(trim(find_channel.name))
$$;
revoke execute on function "better_supabase"."find_channel"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_channel"(uuid, text) to authenticated, service_role;

-- The channels linked to a record that the caller can see, by name.
create or replace function "better_supabase"."channels_for_record"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."subject_type" = channels_for_record.subject_type and x."subject_id" = channels_for_record.subject_id
$$;
revoke execute on function "better_supabase"."channels_for_record"(text, text) from public, anon;
grant execute on function "better_supabase"."channels_for_record"(text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."channels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."channels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."channels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."channels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."channels"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.channels.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_channel"(tenant uuid, name text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_channel"($1, $2, $3, $4) $$;
revoke execute on function "api"."create_channel"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "api"."create_channel"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

create or replace function "api"."update_channel"(channel uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_channel"($1, $2) $$;
revoke execute on function "api"."update_channel"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_channel"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."join_channel"(channel uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."join_channel"($1) $$;
revoke execute on function "api"."join_channel"(uuid) from public, anon;
grant execute on function "api"."join_channel"(uuid) to authenticated, service_role;

create or replace function "api"."leave_channel"(channel uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."leave_channel"($1) $$;
revoke execute on function "api"."leave_channel"(uuid) from public, anon;
grant execute on function "api"."leave_channel"(uuid) to authenticated, service_role;

create or replace function "api"."invite_to_channel"(channel uuid, users uuid[])
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."invite_to_channel"($1, $2) $$;
revoke execute on function "api"."invite_to_channel"(uuid, uuid[]) from public, anon;
grant execute on function "api"."invite_to_channel"(uuid, uuid[]) to authenticated, service_role;

create or replace function "api"."archive_channel"(channel uuid, archived boolean default true)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_channel"($1, $2) $$;
revoke execute on function "api"."archive_channel"(uuid, boolean) from public, anon;
grant execute on function "api"."archive_channel"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."list_channels"(tenant uuid, browse boolean default false, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_channels"($1, $2, $3) $$;
revoke execute on function "api"."list_channels"(uuid, boolean, boolean) from public, anon;
grant execute on function "api"."list_channels"(uuid, boolean, boolean) to authenticated, service_role;

create or replace function "api"."page_channels"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_channels"($1, $2) $$;
revoke execute on function "api"."page_channels"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_channels"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_channel"(channel uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_channel"($1) $$;
revoke execute on function "api"."get_channel"(uuid) from public, anon;
grant execute on function "api"."get_channel"(uuid) to authenticated, service_role;

create or replace function "api"."find_channel"(tenant uuid, name text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."find_channel"($1, $2) $$;
revoke execute on function "api"."find_channel"(uuid, text) from public, anon;
grant execute on function "api"."find_channel"(uuid, text) to authenticated, service_role;

create or replace function "api"."channels_for_record"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."channels_for_record"($1, $2) $$;
revoke execute on function "api"."channels_for_record"(text, text) from public, anon;
grant execute on function "api"."channels_for_record"(text, text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block-data channels
-- @bsb-hash sha256:235ba24a4cb73e5c97210335a1509205dbcc924ac9a205f879979dbcb86375c2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('channels', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block channels@1 managed
-- @bsb-hash sha256:d72bcbe63b2c56e7fc83e106d55aeb3a08f3610985f9fd99b8131596d3cb64a4
-- Named conversations on the messaging core: public channels anyone in the tenant reads and joins, private ones for their members, each with a topic, a purpose and an optional linked record. Create, rename, join, leave and browse; messages, threads, typing and read markers come from messaging.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Channels: named conversations in a tenant, public (read by the tenant) or
-- private (read by their members), with a topic, a purpose and an optional
-- linked record. Messages, threads, typing and read markers come from the
-- messaging module; a channel's id is its conversation's id.

-- better_supabase.channels is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."channels" add column if not exists "id" uuid references "better_supabase"."conversations" ("id") on delete cascade;
alter table "better_supabase"."channels" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."channels" add column if not exists "name" text constraint bsb_channels_name_check check ("name" ~ '^[a-z0-9][a-z0-9_-]{0,79}$');
alter table "better_supabase"."channels" add column if not exists "visibility" text not null default 'public' constraint bsb_channels_visibility_check check ("visibility" in ('public', 'private'));
alter table "better_supabase"."channels" add column if not exists "topic" text constraint bsb_channels_topic_check check ("topic" is null or length("topic") <= 250);
alter table "better_supabase"."channels" add column if not exists "purpose" text constraint bsb_channels_purpose_check check ("purpose" is null or length("purpose") <= 250);
alter table "better_supabase"."channels" add column if not exists "subject_type" text;
alter table "better_supabase"."channels" add column if not exists "subject_id" text;
alter table "better_supabase"."channels" add column if not exists "created_by" uuid;
alter table "better_supabase"."channels" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."channels" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "channels_id_idx" on "better_supabase"."channels" ("id");
create unique index if not exists channels_name_idx on "better_supabase"."channels" ("tenant_id", "name");
create index if not exists channels_subject_idx on "better_supabase"."channels" ("tenant_id", "subject_type", "subject_id") where "subject_type" is not null;
alter table "better_supabase"."channels" enable row level security;
grant select on "better_supabase"."channels" to authenticated;
grant all on "better_supabase"."channels" to service_role;

-- A channel is visible when its conversation is: a public one to the tenant,
-- a private one to its members.
create policy bsb_channels_select on "better_supabase"."channels"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"));


-- Creates a channel: a conversation of kind channel with a unique lowercase
-- name in the tenant. attrs: visibility ('public', read by the tenant, or
-- 'private', read by its members), topic, purpose, and subjectType and
-- subjectId to link it to a record. members joins others with the caller.
create or replace function "better_supabase"."create_channel"(tenant uuid, name text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := lower(trim(create_channel.name));
  v_visibility text := coalesce(create_channel.attrs ->> 'visibility', 'public');
  v_conv jsonb;
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_channel.tenant, 'channels.create'), false)) then
    raise exception 'not allowed to create channels here' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  if v_name is null or v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  if (nullif(create_channel.attrs ->> 'subjectType', '') is null) <> (nullif(create_channel.attrs ->> 'subjectId', '') is null) then
    raise exception 'a linked record needs subjectType and subjectId' using errcode = '22023', hint = 'CHANNELS_SUBJECT_INVALID';
  end if;
  if nullif(create_channel.attrs ->> 'subjectType', '') is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(create_channel.attrs ->> 'subjectType', create_channel.attrs ->> 'subjectId', 'read'), false)) then
    raise exception 'no such record you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if coalesce(null::text <> create_channel.tenant::text, false) then
    raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."channels" x where x."tenant_id" = create_channel.tenant and x."name" = v_name) then
    raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
  end if;
  v_conv := "better_supabase"."open_conversation"(
    create_channel.tenant,
    'channel',
    jsonb_build_object('title', v_name, 'access', case v_visibility when 'public' then 'tenant' else 'members' end),
    create_channel.members
  );
  begin
    insert into "better_supabase"."channels" ("id", "tenant_id", "name", "visibility", "topic", "purpose", "subject_type", "subject_id", "created_by")
    values ((v_conv ->> 'id')::uuid, create_channel.tenant, v_name, better_supabase.as_column_type(v_visibility, (null::"better_supabase"."channels")."visibility"),
      nullif(trim(create_channel.attrs ->> 'topic'), ''), nullif(trim(create_channel.attrs ->> 'purpose'), ''),
      nullif(create_channel.attrs ->> 'subjectType', ''), nullif(create_channel.attrs ->> 'subjectId', ''), auth.uid())
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  null;
  select * into v_c from "better_supabase"."conversations" c where c."id" = v_ch."id";
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Renames a channel or changes its topic, purpose or visibility: whoever
-- holds the manage key, or the channel's owner. A key left out of attrs keeps
-- its value; null clears topic and purpose.
create or replace function "better_supabase"."update_channel"(channel uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
  v_name text;
  v_visibility text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_ch from "better_supabase"."channels" x where x."id" = update_channel.channel;
  if not found or not "better_supabase"."can_conversation"(v_ch."id", 'read') then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_ch."tenant_id", 'channels.manage'), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_ch."id" and k."user_id" = auth.uid() and k."role" = 'owner'))) then
    raise exception 'not allowed to change this channel' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  v_name := coalesce(lower(trim(update_channel.attrs ->> 'name')), v_ch."name");
  if v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  v_visibility := coalesce(update_channel.attrs ->> 'visibility', v_ch."visibility"::text);
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  begin
    update "better_supabase"."channels" x set
      "name" = v_name,
      "visibility" = better_supabase.as_column_type(v_visibility, (null::"better_supabase"."channels")."visibility"),
      "topic" = case when update_channel.attrs ? 'topic' then nullif(trim(update_channel.attrs ->> 'topic'), '') else x."topic" end,
      "purpose" = case when update_channel.attrs ? 'purpose' then nullif(trim(update_channel.attrs ->> 'purpose'), '') else x."purpose" end,
      "updated_at" = now()
    where x."id" = v_ch."id"
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  update "better_supabase"."conversations" c set
    "title" = v_name,
    "access" = case v_visibility when 'public' then 'tenant' else 'members' end,
    "updated_at" = now()
  where c."id" = v_ch."id"
  returning * into v_c;
  null;
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."update_channel"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_channel"(uuid, jsonb) to authenticated, service_role;

-- The caller joins a public channel; true when they are a member after it.
create or replace function "better_supabase"."join_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = join_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  perform "better_supabase"."create_conversation_members"(join_channel.channel, array[auth.uid()]);
  return true;
end;
$$;
revoke execute on function "better_supabase"."join_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."join_channel"(uuid) to authenticated, service_role;

-- The caller leaves a channel; false when they weren't a member.
create or replace function "better_supabase"."leave_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = leave_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."delete_conversation_member"(leave_channel.channel, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."leave_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."leave_channel"(uuid) to authenticated, service_role;

-- Adds members to a channel; returns how many joined. The messaging rules
-- apply: members add others to a private channel, a moderator adds anyone.
create or replace function "better_supabase"."invite_to_channel"(channel uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = invite_to_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."create_conversation_members"(invite_to_channel.channel, invite_to_channel.users);
end;
$$;
revoke execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) to authenticated, service_role;

-- Archives a channel (read-only from then on) or restores it: its owner or a
-- moderator, as messaging decides.
create or replace function "better_supabase"."archive_channel"(channel uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = archive_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."archive_conversation"(archive_channel.channel, archive_channel.archived);
end;
$$;
revoke execute on function "better_supabase"."archive_channel"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_channel"(uuid, boolean) to authenticated, service_role;

-- The tenant's channels by name: the caller's, or with browse every channel
-- they can see (public ones and the private ones they are in). Archived
-- channels only with include_archived.
create or replace function "better_supabase"."list_channels"(tenant uuid, browse boolean default false, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = list_channels.tenant
    and (list_channels.include_archived or c."archived_at" is null)
    and (list_channels.browse or exists (
      select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()
    ))
$$;
revoke execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) from public, anon;
grant execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) to authenticated, service_role;

-- The tenant's channels as a keyset page (ADR 1077), by name. filters is
-- { browse (true reads every channel the caller can see, not only theirs),
-- includeArchived, visibility (a value or a list), search (name, topic,
-- purpose), sort (name, createdAt, lastMessageAt), direction, facet, count,
-- limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_channels"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_channels.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility') then
      raise exception 'facet is one of visibility' using errcode = '22023', hint = 'CHANNEL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text end) as v
      from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
      select 1 from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastMessageAt') then
    raise exception 'sort is one of name, createdAt, lastMessageAt' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (
          coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."channels" x
      where x."tenant_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_channels"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_channels"(uuid, jsonb) to authenticated, service_role;

-- One channel by id, or null when the caller can't see it.
create or replace function "better_supabase"."get_channel"(channel uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."id" = get_channel.channel
$$;
revoke execute on function "better_supabase"."get_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."get_channel"(uuid) to authenticated, service_role;

-- One channel by its name in the tenant, or null.
create or replace function "better_supabase"."find_channel"(tenant uuid, name text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."tenant_id" = find_channel.tenant and x."name" = lower(trim(find_channel.name))
$$;
revoke execute on function "better_supabase"."find_channel"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_channel"(uuid, text) to authenticated, service_role;

-- The channels linked to a record that the caller can see, by name.
create or replace function "better_supabase"."channels_for_record"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."subject_type" = channels_for_record.subject_type and x."subject_id" = channels_for_record.subject_id
$$;
revoke execute on function "better_supabase"."channels_for_record"(text, text) from public, anon;
grant execute on function "better_supabase"."channels_for_record"(text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."channels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."channels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."channels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."channels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."channels"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block-data channels
-- @bsb-hash sha256:235ba24a4cb73e5c97210335a1509205dbcc924ac9a205f879979dbcb86375c2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('channels', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block channels@1 managed
-- @bsb-hash sha256:66a04b0fffd7b6a2be754d03a78ab355bdc222ef1794e9cf0f55fcb966ba167f
-- Named conversations on the messaging core: public channels anyone in the tenant reads and joins, private ones for their members, each with a topic, a purpose and an optional linked record. Create, rename, join, leave and browse; messages, threads, typing and read markers come from messaging.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Channels: named conversations in a tenant, public (read by the tenant) or
-- private (read by their members), with a topic, a purpose and an optional
-- linked record. Messages, threads, typing and read markers come from the
-- messaging module; a channel's id is its conversation's id.

create table "better_supabase"."channels" (
  "id" uuid primary key references "better_supabase"."conversations" ("id") on delete cascade,
  "org_id" uuid not null,
  "name" text not null constraint bsb_channels_name_check check ("name" ~ '^[a-z0-9][a-z0-9_-]{0,79}$'),
  "visibility" text not null default 'public' constraint bsb_channels_visibility_check check ("visibility" in ('public', 'private')),
  "topic" text constraint bsb_channels_topic_check check ("topic" is null or length("topic") <= 250),
  "purpose" text constraint bsb_channels_purpose_check check ("purpose" is null or length("purpose") <= 250),
  "subject_type" text,
  "subject_id" text,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_channels_check check (("subject_type" is null) = ("subject_id" is null))
);
create unique index channels_name_idx on "better_supabase"."channels" ("org_id", "name");
create index channels_subject_idx on "better_supabase"."channels" ("org_id", "subject_type", "subject_id") where "subject_type" is not null;
alter table "better_supabase"."channels" enable row level security;
revoke all on "better_supabase"."channels" from public, anon, authenticated;
grant select on "better_supabase"."channels" to authenticated;
grant all on "better_supabase"."channels" to service_role;

-- A channel is visible when its conversation is: a public one to the tenant,
-- a private one to its members.
create policy bsb_channels_read on "better_supabase"."channels"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"));


-- Creates a channel: a conversation of kind channel with a unique lowercase
-- name in the tenant. attrs: visibility ('public', read by the tenant, or
-- 'private', read by its members), topic, purpose, and subjectType and
-- subjectId to link it to a record. members joins others with the caller.
create or replace function "better_supabase"."create_channel"(tenant uuid, name text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := lower(trim(create_channel.name));
  v_visibility text := coalesce(create_channel.attrs ->> 'visibility', 'public');
  v_conv jsonb;
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_channel.tenant, 'channels.create'), false)) then
    raise exception 'not allowed to create channels here' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  if v_name is null or v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  if (nullif(create_channel.attrs ->> 'subjectType', '') is null) <> (nullif(create_channel.attrs ->> 'subjectId', '') is null) then
    raise exception 'a linked record needs subjectType and subjectId' using errcode = '22023', hint = 'CHANNELS_SUBJECT_INVALID';
  end if;
  if nullif(create_channel.attrs ->> 'subjectType', '') is not null
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(create_channel.attrs ->> 'subjectType', create_channel.attrs ->> 'subjectId', 'read'), false)) then
    raise exception 'no such record you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if coalesce(null::text <> create_channel.tenant::text, false) then
    raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."channels" x where x."org_id" = create_channel.tenant and x."name" = v_name) then
    raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
  end if;
  v_conv := "better_supabase"."open_conversation"(
    create_channel.tenant,
    'channel',
    jsonb_build_object('title', v_name, 'access', case v_visibility when 'public' then 'tenant' else 'members' end),
    create_channel.members
  );
  begin
    insert into "better_supabase"."channels" ("id", "org_id", "name", "visibility", "topic", "purpose", "subject_type", "subject_id", "created_by")
    values ((v_conv ->> 'id')::uuid, create_channel.tenant, v_name, v_visibility,
      nullif(trim(create_channel.attrs ->> 'topic'), ''), nullif(trim(create_channel.attrs ->> 'purpose'), ''),
      nullif(create_channel.attrs ->> 'subjectType', ''), nullif(create_channel.attrs ->> 'subjectId', ''), auth.uid())
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  null;
  select * into v_c from "better_supabase"."conversations" c where c."id" = v_ch."id";
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_channel"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Renames a channel or changes its topic, purpose or visibility: whoever
-- holds the manage key, or the channel's owner. A key left out of attrs keeps
-- its value; null clears topic and purpose.
create or replace function "better_supabase"."update_channel"(channel uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ch "better_supabase"."channels";
  v_c "better_supabase"."conversations";
  v_name text;
  v_visibility text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_ch from "better_supabase"."channels" x where x."id" = update_channel.channel;
  if not found or not "better_supabase"."can_conversation"(v_ch."id", 'read') then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_ch."org_id", 'channels.manage'), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_ch."id" and k."user_id" = auth.uid() and k."role" = 'owner'))) then
    raise exception 'not allowed to change this channel' using errcode = '42501', hint = 'CHANNELS_FORBIDDEN';
  end if;
  v_name := coalesce(lower(trim(update_channel.attrs ->> 'name')), v_ch."name");
  if v_name !~ '^[a-z0-9][a-z0-9_-]{0,79}$' then
    raise exception 'a channel name is 1 to 80 lowercase letters, digits, - or _, starting with a letter or digit' using errcode = '22023', hint = 'CHANNELS_NAME_INVALID';
  end if;
  v_visibility := coalesce(update_channel.attrs ->> 'visibility', v_ch."visibility"::text);
  if v_visibility not in ('public', 'private') then
    raise exception 'a channel is public or private' using errcode = '22023', hint = 'CHANNELS_VISIBILITY_INVALID';
  end if;
  begin
    update "better_supabase"."channels" x set
      "name" = v_name,
      "visibility" = v_visibility,
      "topic" = case when update_channel.attrs ? 'topic' then nullif(trim(update_channel.attrs ->> 'topic'), '') else x."topic" end,
      "purpose" = case when update_channel.attrs ? 'purpose' then nullif(trim(update_channel.attrs ->> 'purpose'), '') else x."purpose" end,
      "updated_at" = now()
    where x."id" = v_ch."id"
    returning * into v_ch;
  exception
    when unique_violation then
      raise exception 'a channel with this name exists' using errcode = '23505', hint = 'CHANNELS_NAME_TAKEN';
    when check_violation then
      raise exception 'a channel field has an invalid value' using errcode = '22023', hint = 'CHANNELS_INVALID';
  end;
  update "better_supabase"."conversations" c set
    "title" = v_name,
    "access" = case v_visibility when 'public' then 'tenant' else 'members' end,
    "updated_at" = now()
  where c."id" = v_ch."id"
  returning * into v_c;
  null;
  return to_jsonb(v_ch) || jsonb_build_object(
      'archivedAt', v_c."archived_at",
      'lastMessageAt', v_c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = v_c."id")
    );
end;
$$;
revoke execute on function "better_supabase"."update_channel"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_channel"(uuid, jsonb) to authenticated, service_role;

-- The caller joins a public channel; true when they are a member after it.
create or replace function "better_supabase"."join_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = join_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  perform "better_supabase"."create_conversation_members"(join_channel.channel, array[auth.uid()]);
  return true;
end;
$$;
revoke execute on function "better_supabase"."join_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."join_channel"(uuid) to authenticated, service_role;

-- The caller leaves a channel; false when they weren't a member.
create or replace function "better_supabase"."leave_channel"(channel uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (select 1 from "better_supabase"."channels" x where x."id" = leave_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."delete_conversation_member"(leave_channel.channel, auth.uid());
end;
$$;
revoke execute on function "better_supabase"."leave_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."leave_channel"(uuid) to authenticated, service_role;

-- Adds members to a channel; returns how many joined. The messaging rules
-- apply: members add others to a private channel, a moderator adds anyone.
create or replace function "better_supabase"."invite_to_channel"(channel uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = invite_to_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."create_conversation_members"(invite_to_channel.channel, invite_to_channel.users);
end;
$$;
revoke execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."invite_to_channel"(uuid, uuid[]) to authenticated, service_role;

-- Archives a channel (read-only from then on) or restores it: its owner or a
-- moderator, as messaging decides.
create or replace function "better_supabase"."archive_channel"(channel uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."channels" x where x."id" = archive_channel.channel) then
    raise exception 'no such channel you can read' using errcode = 'P0002', hint = 'CHANNELS_NOT_FOUND';
  end if;
  return "better_supabase"."archive_conversation"(archive_channel.channel, archive_channel.archived);
end;
$$;
revoke execute on function "better_supabase"."archive_channel"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_channel"(uuid, boolean) to authenticated, service_role;

-- The tenant's channels by name: the caller's, or with browse every channel
-- they can see (public ones and the private ones they are in). Archived
-- channels only with include_archived.
create or replace function "better_supabase"."list_channels"(tenant uuid, browse boolean default false, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."org_id" = list_channels.tenant
    and (list_channels.include_archived or c."archived_at" is null)
    and (list_channels.browse or exists (
      select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()
    ))
$$;
revoke execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) from public, anon;
grant execute on function "better_supabase"."list_channels"(uuid, boolean, boolean) to authenticated, service_role;

-- The tenant's channels as a keyset page (ADR 1077), by name. filters is
-- { browse (true reads every channel the caller can see, not only theirs),
-- includeArchived, visibility (a value or a list), search (name, topic,
-- purpose), sort (name, createdAt, lastMessageAt), direction, facet, count,
-- limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_channels"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_channels.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('visibility') then
      raise exception 'facet is one of visibility' using errcode = '22023', hint = 'CHANNEL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'visibility' then (x."visibility")::text end) as v
      from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
      select 1 from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastMessageAt') then
    raise exception 'sort is one of name, createdAt, lastMessageAt' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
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
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CHANNEL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, (select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) from "better_supabase"."conversations" c where c."id" = x."id") as j, jsonb_build_array((coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
        and (v_after is null or (
          coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select c."last_message_at" from "better_supabase"."conversations" c where c."id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."channels" x
      where x."org_id" = page_channels.tenant
        and exists (select 1 from "better_supabase"."conversations" c where c."id" = x."id" and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or c."archived_at" is null))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'browse') = 'array' then v_filters #>> '{browse,0}' else v_filters ->> 'browse' end, '') = 'true', false) or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()))
        and (
      not (
        v_filters -> 'visibility' is not null
        and jsonb_typeof(v_filters -> 'visibility') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'visibility') = 'array'
          and jsonb_array_length(v_filters -> 'visibility') = 0
        )
      )
      or x."visibility"::text = any((case
        when jsonb_typeof(v_filters -> 'visibility') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'visibility'))
        else array[v_filters ->> 'visibility']
      end)::text[])
    )
        and (v_search is null or x."name" ilike v_search or x."topic" ilike v_search or x."purpose" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_channels"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_channels"(uuid, jsonb) to authenticated, service_role;

-- One channel by id, or null when the caller can't see it.
create or replace function "better_supabase"."get_channel"(channel uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."id" = get_channel.channel
$$;
revoke execute on function "better_supabase"."get_channel"(uuid) from public, anon;
grant execute on function "better_supabase"."get_channel"(uuid) to authenticated, service_role;

-- One channel by its name in the tenant, or null.
create or replace function "better_supabase"."find_channel"(tenant uuid, name text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    )
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."org_id" = find_channel.tenant and x."name" = lower(trim(find_channel.name))
$$;
revoke execute on function "better_supabase"."find_channel"(uuid, text) from public, anon;
grant execute on function "better_supabase"."find_channel"(uuid, text) to authenticated, service_role;

-- The channels linked to a record that the caller can see, by name.
create or replace function "better_supabase"."channels_for_record"(subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object(
      'archivedAt', c."archived_at",
      'lastMessageAt', c."last_message_at",
      'role', (select k."role" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'memberCount', (select count(*) from "better_supabase"."conversation_members" k where k."conversation_id" = c."id")
    ) order by x."name"), '[]'::jsonb)
  from "better_supabase"."channels" x
  join "better_supabase"."conversations" c on c."id" = x."id"
  where x."subject_type" = channels_for_record.subject_type and x."subject_id" = channels_for_record.subject_id
$$;
revoke execute on function "better_supabase"."channels_for_record"(text, text) from public, anon;
grant execute on function "better_supabase"."channels_for_record"(text, text) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."channels" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "better_supabase"."channels"."id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."channels" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."channels" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."channels" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."channels"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_130_channels.sql
-- better-supabase module: channels
-- @bsb-block-data channels
-- @bsb-hash sha256:235ba24a4cb73e5c97210335a1509205dbcc924ac9a205f879979dbcb86375c2
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('channels', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
