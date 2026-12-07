-- ==== alone: schema supabase/schemas/900_better_supabase_022_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:779c0d80e60290378877570d22b79260978d588e494385d6c4d0c2d51a93f550
-- Partner companies that manage tenants. Assigning a tenant, the partner permission check, and ending support sessions when a partner is disabled.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Partners. A tenant's partner changes only through assign_tenant_partner.
create table "better_supabase"."partners" (
  "id" uuid primary key default gen_random_uuid(),
  "name" text not null,
  "slug" text not null unique,
  "disabled_at" timestamptz
);

create table "better_supabase"."partner_members" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id"),
  "user_id" uuid not null,
  "role" text not null,
  "disabled_at" timestamptz,
  primary key ("partner_id", "user_id")
);

create table "better_supabase"."partner_scopes" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id"),
  "scope" text not null,
  "value" text not null,
  primary key ("partner_id", "scope", "value")
);

alter table "public"."organizations"
  add column partner_id uuid references "better_supabase"."partners" ("id");

create or replace function "better_supabase"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.jwt() -> 'act' is not null then
    return false;
  end if;
  if not exists (
    select 1 from "better_supabase"."partners" p
    where p."id" = partner_can.partner and p."disabled_at" is null
  ) then
    return false;
  end if;
  return exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = partner_can.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and false
  );
end;
$$;

revoke execute on function "better_supabase"."partner_can"(uuid, text) from public, anon;
grant execute on function "better_supabase"."partner_can"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."partner_tenant_ids"(permission text)
returns setof uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission;
  cached text;
  found jsonb;
begin
  if auth.jwt() -> 'act' is not null then
    return;
  end if;
  cached := better_supabase.memo_slot_get(slot);
  if cached is not null then
    return query
      select value::uuid
      from jsonb_array_elements_text(cached::jsonb) as value;
    return;
  end if;
  select coalesce(jsonb_agg(q.id), '[]'::jsonb) into found
  from (select t."id"
  from "public"."organizations" t
  join "better_supabase"."partner_members" m on m."partner_id" = t.partner_id
  join "better_supabase"."partners" p on p."id" = t.partner_id
  where m."user_id" = auth.uid()
    and m."disabled_at" is null
    and p."disabled_at" is null
    and false) as q(id);
  perform better_supabase.memo_slot_set(slot, found::text);
  return query
    select value::uuid
    from jsonb_array_elements_text(found) as value;
end;
$$;

revoke execute on function "better_supabase"."partner_tenant_ids"(text) from public, anon;
grant execute on function "better_supabase"."partner_tenant_ids"(text) to authenticated, service_role;

create or replace function "better_supabase"."is_partner_member"(subject uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."partner_members" m
    join "better_supabase"."partners" p on p."id" = m."partner_id"
    where m."user_id" = subject
      and m."disabled_at" is null
      and p."disabled_at" is null
  )
$$;

revoke execute on function "better_supabase"."is_partner_member"(uuid) from public, anon;
grant execute on function "better_supabase"."is_partner_member"(uuid) to authenticated, service_role;
revoke execute on function "better_supabase"."is_partner_member"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."is_partner_member"(uuid) to service_role;

create or replace function "better_supabase"."assign_tenant_partner"(tenant uuid, partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Not allowed to assign a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select t.partner_id into previous from "public"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "better_supabase"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "public"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    
  end if;
  null;
end;
$$;

revoke execute on function "better_supabase"."assign_tenant_partner"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."assign_tenant_partner"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."detach_tenant_partner"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Not allowed to detach a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select t.partner_id into previous from "public"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "public"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  
  null;
end;
$$;

revoke execute on function "better_supabase"."detach_tenant_partner"(uuid) from public, anon;
grant execute on function "better_supabase"."detach_tenant_partner"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."disable_partner"(partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.disable')) then
    raise exception 'Not allowed to disable a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  update "better_supabase"."partners"
  set "disabled_at" = now()
  where "id" = disable_partner.partner and "disabled_at" is null;
  if not found then
    return;
  end if;
  
  null;
end;
$$;

revoke execute on function "better_supabase"."disable_partner"(uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."disable_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.disable')) then
    raise exception 'Not allowed to disable a partner member' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  update "better_supabase"."partner_members"
  set "disabled_at" = now()
  where "partner_id" = disable_partner_member.partner
    and "user_id" = disable_partner_member.subject
    and "disabled_at" is null;
  if found then
    
  end if;
end;
$$;

revoke execute on function "better_supabase"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner_member"(uuid, uuid) to authenticated, service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_022_partners.sql
-- better-supabase module: partners
-- @bsb-block-data partners
-- @bsb-hash sha256:b0156560e9e84b2f8ab89d34e28cbb82d420a4e9dc9e474e68228e6d131a579c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('partners', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_022_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:d583945ebfadd56652db6bcbdff0e2c271316ea8a62dcb7a3e90e52ae34f7919
-- Partner companies that manage tenants. Assigning a tenant, the partner permission check, and ending support sessions when a partner is disabled.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Partners. A tenant's partner changes only through assign_tenant_partner.
create table "better_supabase"."partners" (
  "id" uuid primary key default gen_random_uuid(),
  "name" text not null,
  "slug" text not null unique,
  "disabled_at" timestamptz
);

create table "better_supabase"."partner_members" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id"),
  "user_id" uuid not null,
  "role" text not null,
  "disabled_at" timestamptz,
  primary key ("partner_id", "user_id")
);

create table "better_supabase"."partner_scopes" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id"),
  "scope" text not null,
  "value" text not null,
  primary key ("partner_id", "scope", "value")
);

alter table "public"."organizations"
  add column partner_id uuid references "better_supabase"."partners" ("id");

create or replace function "better_supabase"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.jwt() -> 'act' is not null then
    return false;
  end if;
  if not exists (
    select 1 from "better_supabase"."partners" p
    where p."id" = partner_can.partner and p."disabled_at" is null
  ) then
    return false;
  end if;
  return exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = partner_can.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and false
  );
end;
$$;

revoke execute on function "better_supabase"."partner_can"(uuid, text) from public, anon;
grant execute on function "better_supabase"."partner_can"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."partner_tenant_ids"(permission text)
returns setof uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission;
  cached text;
  found jsonb;
begin
  if auth.jwt() -> 'act' is not null then
    return;
  end if;
  cached := better_supabase.memo_slot_get(slot);
  if cached is not null then
    return query
      select value::uuid
      from jsonb_array_elements_text(cached::jsonb) as value;
    return;
  end if;
  select coalesce(jsonb_agg(q.id), '[]'::jsonb) into found
  from (select t."id"
  from "public"."organizations" t
  join "better_supabase"."partner_members" m on m."partner_id" = t.partner_id
  join "better_supabase"."partners" p on p."id" = t.partner_id
  where m."user_id" = auth.uid()
    and m."disabled_at" is null
    and p."disabled_at" is null
    and false) as q(id);
  perform better_supabase.memo_slot_set(slot, found::text);
  return query
    select value::uuid
    from jsonb_array_elements_text(found) as value;
end;
$$;

revoke execute on function "better_supabase"."partner_tenant_ids"(text) from public, anon;
grant execute on function "better_supabase"."partner_tenant_ids"(text) to authenticated, service_role;

create or replace function "better_supabase"."is_partner_member"(subject uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."partner_members" m
    join "better_supabase"."partners" p on p."id" = m."partner_id"
    where m."user_id" = subject
      and m."disabled_at" is null
      and p."disabled_at" is null
  )
$$;

revoke execute on function "better_supabase"."is_partner_member"(uuid) from public, anon;
grant execute on function "better_supabase"."is_partner_member"(uuid) to authenticated, service_role;
revoke execute on function "better_supabase"."is_partner_member"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."is_partner_member"(uuid) to service_role;

create or replace function "better_supabase"."assign_tenant_partner"(tenant uuid, partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Not allowed to assign a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select t.partner_id into previous from "public"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "better_supabase"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "public"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    perform "better_supabase"."apply_support_grant_end"('partners/' || previous::text);
  end if;
  perform "better_supabase".emit_event('partner.assigned', jsonb_build_object('partnerId', assign_tenant_partner.partner, 'organizationId', assign_tenant_partner.tenant), 'partners/' || assign_tenant_partner.partner::text, (assign_tenant_partner.tenant)::text, null, 'better-supabase/partners');
end;
$$;

revoke execute on function "better_supabase"."assign_tenant_partner"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."assign_tenant_partner"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."detach_tenant_partner"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Not allowed to detach a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select t.partner_id into previous from "public"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "public"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  perform "better_supabase"."apply_support_grant_end"('partners/' || previous::text);
  perform "better_supabase".emit_event('partner.detached', jsonb_build_object('partnerId', previous, 'organizationId', detach_tenant_partner.tenant), 'partners/' || previous::text, (detach_tenant_partner.tenant)::text, null, 'better-supabase/partners');
end;
$$;

revoke execute on function "better_supabase"."detach_tenant_partner"(uuid) from public, anon;
grant execute on function "better_supabase"."detach_tenant_partner"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."disable_partner"(partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.disable')) then
    raise exception 'Not allowed to disable a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  update "better_supabase"."partners"
  set "disabled_at" = now()
  where "id" = disable_partner.partner and "disabled_at" is null;
  if not found then
    return;
  end if;
  perform "better_supabase"."apply_support_grant_end"('partners/' || disable_partner.partner::text);
  perform "better_supabase".emit_event('partner.disabled', jsonb_build_object('partnerId', disable_partner.partner), 'partners/' || disable_partner.partner::text, null, null, 'better-supabase/partners');
end;
$$;

revoke execute on function "better_supabase"."disable_partner"(uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."disable_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.disable')) then
    raise exception 'Not allowed to disable a partner member' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  update "better_supabase"."partner_members"
  set "disabled_at" = now()
  where "partner_id" = disable_partner_member.partner
    and "user_id" = disable_partner_member.subject
    and "disabled_at" is null;
  if found then
    perform "better_supabase"."apply_support_grant_end"('partners/' || disable_partner_member.partner::text);
  end if;
end;
$$;

revoke execute on function "better_supabase"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner_member"(uuid, uuid) to authenticated, service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_022_partners.sql
-- better-supabase module: partners
-- @bsb-block-data partners
-- @bsb-hash sha256:b0156560e9e84b2f8ab89d34e28cbb82d420a4e9dc9e474e68228e6d131a579c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('partners', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_022_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:5220068ca89ea2d9d040cd5f2c076bd707268b726a99e013499ee0114528ee7e
-- Partner companies that manage tenants. Assigning a tenant, the partner permission check, and ending support sessions when a partner is disabled.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Partners. A tenant's partner changes only through assign_tenant_partner.
create table "app_private"."partners" (
  "id" uuid primary key default gen_random_uuid(),
  "name" text not null,
  "slug" text not null unique,
  "disabled_at" timestamptz
);

create table "app_private"."partner_members" (
  "partner_id" uuid not null references "app_private"."partners" ("id"),
  "user_id" uuid not null,
  "role" text not null,
  "disabled_at" timestamptz,
  primary key ("partner_id", "user_id")
);

create table "app_private"."partner_scopes" (
  "partner_id" uuid not null references "app_private"."partners" ("id"),
  "scope" text not null,
  "value" text not null,
  primary key ("partner_id", "scope", "value")
);

alter table "public"."organizations"
  add column partner_id uuid references "app_private"."partners" ("id");

create or replace function "app_private"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.jwt() -> 'act' is not null then
    return false;
  end if;
  if not exists (
    select 1 from "app_private"."partners" p
    where p."id" = partner_can.partner and p."disabled_at" is null
  ) then
    return false;
  end if;
  return exists (
    select 1 from "app_private"."partner_members" m
    where m."partner_id" = partner_can.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and false
  );
end;
$$;

revoke execute on function "app_private"."partner_can"(uuid, text) from public, anon;
grant execute on function "app_private"."partner_can"(uuid, text) to authenticated, service_role;

create or replace function "app_private"."partner_tenant_ids"(permission text)
returns setof uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission;
  cached text;
  found jsonb;
begin
  if auth.jwt() -> 'act' is not null then
    return;
  end if;
  cached := better_supabase.memo_slot_get(slot);
  if cached is not null then
    return query
      select value::uuid
      from jsonb_array_elements_text(cached::jsonb) as value;
    return;
  end if;
  select coalesce(jsonb_agg(q.id), '[]'::jsonb) into found
  from (select t."id"
  from "public"."organizations" t
  join "app_private"."partner_members" m on m."partner_id" = t.partner_id
  join "app_private"."partners" p on p."id" = t.partner_id
  where m."user_id" = auth.uid()
    and m."disabled_at" is null
    and p."disabled_at" is null
    and false) as q(id);
  perform better_supabase.memo_slot_set(slot, found::text);
  return query
    select value::uuid
    from jsonb_array_elements_text(found) as value;
end;
$$;

revoke execute on function "app_private"."partner_tenant_ids"(text) from public, anon;
grant execute on function "app_private"."partner_tenant_ids"(text) to authenticated, service_role;

create or replace function "app_private"."is_partner_member"(subject uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "app_private"."partner_members" m
    join "app_private"."partners" p on p."id" = m."partner_id"
    where m."user_id" = subject
      and m."disabled_at" is null
      and p."disabled_at" is null
  )
$$;

revoke execute on function "app_private"."is_partner_member"(uuid) from public, anon;
grant execute on function "app_private"."is_partner_member"(uuid) to authenticated, service_role;
revoke execute on function "app_private"."is_partner_member"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."is_partner_member"(uuid) to service_role;

create or replace function "app_private"."assign_tenant_partner"(tenant uuid, partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Not allowed to assign a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select t.partner_id into previous from "public"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "app_private"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "public"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    
  end if;
  null;
end;
$$;

revoke execute on function "app_private"."assign_tenant_partner"(uuid, uuid) from public, anon;
grant execute on function "app_private"."assign_tenant_partner"(uuid, uuid) to authenticated, service_role;

create or replace function "app_private"."detach_tenant_partner"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Not allowed to detach a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select t.partner_id into previous from "public"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "public"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  
  null;
end;
$$;

revoke execute on function "app_private"."detach_tenant_partner"(uuid) from public, anon;
grant execute on function "app_private"."detach_tenant_partner"(uuid) to authenticated, service_role;

create or replace function "app_private"."disable_partner"(partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.disable')) then
    raise exception 'Not allowed to disable a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  update "app_private"."partners"
  set "disabled_at" = now()
  where "id" = disable_partner.partner and "disabled_at" is null;
  if not found then
    return;
  end if;
  
  null;
end;
$$;

revoke execute on function "app_private"."disable_partner"(uuid) from public, anon;
grant execute on function "app_private"."disable_partner"(uuid) to authenticated, service_role;

create or replace function "app_private"."disable_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.disable')) then
    raise exception 'Not allowed to disable a partner member' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  update "app_private"."partner_members"
  set "disabled_at" = now()
  where "partner_id" = disable_partner_member.partner
    and "user_id" = disable_partner_member.subject
    and "disabled_at" is null;
  if found then
    
  end if;
end;
$$;

revoke execute on function "app_private"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "app_private"."disable_partner_member"(uuid, uuid) to authenticated, service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_022_partners.sql
-- better-supabase module: partners
-- @bsb-block-data partners
-- @bsb-hash sha256:b0156560e9e84b2f8ab89d34e28cbb82d420a4e9dc9e474e68228e6d131a579c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('partners', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_022_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:887f425d75157d9f16acdcd5b7c7ffd8e2f802ab526ef725580436b31ae8c916
-- Partner companies that manage tenants. Assigning a tenant, the partner permission check, and ending support sessions when a partner is disabled.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Partners. A tenant's partner changes only through assign_tenant_partner.
create table "better_supabase"."partners" (
  "id" uuid primary key default gen_random_uuid(),
  "name" text not null,
  "slug" text not null unique,
  "disabled_at" timestamptz
);

create table "better_supabase"."partner_members" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id"),
  "user_id" uuid not null,
  "role" text not null,
  "disabled_at" timestamptz,
  primary key ("partner_id", "user_id")
);

create table "better_supabase"."partner_scopes" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id"),
  "scope" text not null,
  "value" text not null,
  primary key ("partner_id", "scope", "value")
);

alter table "public"."organizations"
  add column partner_id uuid references "better_supabase"."partners" ("id");

create or replace function "better_supabase"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.jwt() -> 'act' is not null then
    return false;
  end if;
  if not exists (
    select 1 from "better_supabase"."partners" p
    where p."id" = partner_can.partner and p."disabled_at" is null
  ) then
    return false;
  end if;
  return exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = partner_can.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and false
  );
end;
$$;

revoke execute on function "better_supabase"."partner_can"(uuid, text) from public, anon;
grant execute on function "better_supabase"."partner_can"(uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."partner_tenant_ids"(permission text)
returns setof uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission;
  cached text;
  found jsonb;
begin
  if auth.jwt() -> 'act' is not null then
    return;
  end if;
  cached := better_supabase.memo_slot_get(slot);
  if cached is not null then
    return query
      select value::uuid
      from jsonb_array_elements_text(cached::jsonb) as value;
    return;
  end if;
  select coalesce(jsonb_agg(q.id), '[]'::jsonb) into found
  from (select t."id"
  from "public"."organizations" t
  join "better_supabase"."partner_members" m on m."partner_id" = t.partner_id
  join "better_supabase"."partners" p on p."id" = t.partner_id
  where m."user_id" = auth.uid()
    and m."disabled_at" is null
    and p."disabled_at" is null
    and false) as q(id);
  perform better_supabase.memo_slot_set(slot, found::text);
  return query
    select value::uuid
    from jsonb_array_elements_text(found) as value;
end;
$$;

revoke execute on function "better_supabase"."partner_tenant_ids"(text) from public, anon;
grant execute on function "better_supabase"."partner_tenant_ids"(text) to authenticated, service_role;

create or replace function "better_supabase"."is_partner_member"(subject uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."partner_members" m
    join "better_supabase"."partners" p on p."id" = m."partner_id"
    where m."user_id" = subject
      and m."disabled_at" is null
      and p."disabled_at" is null
  )
$$;

revoke execute on function "better_supabase"."is_partner_member"(uuid) from public, anon;
grant execute on function "better_supabase"."is_partner_member"(uuid) to authenticated, service_role;
revoke execute on function "better_supabase"."is_partner_member"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."is_partner_member"(uuid) to service_role;

create or replace function "better_supabase"."assign_tenant_partner"(tenant uuid, partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Not allowed to assign a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select t.partner_id into previous from "public"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "better_supabase"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "public"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    
  end if;
  null;
end;
$$;

revoke execute on function "better_supabase"."assign_tenant_partner"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."assign_tenant_partner"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."detach_tenant_partner"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Not allowed to detach a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select t.partner_id into previous from "public"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "public"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  
  null;
end;
$$;

revoke execute on function "better_supabase"."detach_tenant_partner"(uuid) from public, anon;
grant execute on function "better_supabase"."detach_tenant_partner"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."disable_partner"(partner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.disable')) then
    raise exception 'Not allowed to disable a partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  update "better_supabase"."partners"
  set "disabled_at" = now()
  where "id" = disable_partner.partner and "disabled_at" is null;
  if not found then
    return;
  end if;
  
  null;
end;
$$;

revoke execute on function "better_supabase"."disable_partner"(uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."disable_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.disable')) then
    raise exception 'Not allowed to disable a partner member' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  update "better_supabase"."partner_members"
  set "disabled_at" = now()
  where "partner_id" = disable_partner_member.partner
    and "user_id" = disable_partner_member.subject
    and "disabled_at" is null;
  if found then
    
  end if;
end;
$$;

revoke execute on function "better_supabase"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner_member"(uuid, uuid) to authenticated, service_role;

-- blocks.partners.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."partner_can"(partner uuid, permission text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."partner_can"($1, $2) $$;
revoke execute on function "api"."partner_can"(uuid, text) from public, anon;
grant execute on function "api"."partner_can"(uuid, text) to authenticated, service_role;

create or replace function "api"."partner_tenant_ids"(permission text)
returns setof uuid
language sql
security invoker
set search_path = ''
as $$ select * from "better_supabase"."partner_tenant_ids"($1) $$;
revoke execute on function "api"."partner_tenant_ids"(text) from public, anon;
grant execute on function "api"."partner_tenant_ids"(text) to authenticated, service_role;

create or replace function "api"."is_partner_member"(subject uuid)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."is_partner_member"($1) $$;
revoke execute on function "api"."is_partner_member"(uuid) from public, anon, authenticated;
grant execute on function "api"."is_partner_member"(uuid) to service_role;

create or replace function "api"."assign_tenant_partner"(tenant uuid, partner uuid)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."assign_tenant_partner"($1, $2) $$;
revoke execute on function "api"."assign_tenant_partner"(uuid, uuid) from public, anon;
grant execute on function "api"."assign_tenant_partner"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."detach_tenant_partner"(tenant uuid)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."detach_tenant_partner"($1) $$;
revoke execute on function "api"."detach_tenant_partner"(uuid) from public, anon;
grant execute on function "api"."detach_tenant_partner"(uuid) to authenticated, service_role;

create or replace function "api"."disable_partner"(partner uuid)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."disable_partner"($1) $$;
revoke execute on function "api"."disable_partner"(uuid) from public, anon;
grant execute on function "api"."disable_partner"(uuid) to authenticated, service_role;

create or replace function "api"."disable_partner_member"(partner uuid, subject uuid)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."disable_partner_member"($1, $2) $$;
revoke execute on function "api"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "api"."disable_partner_member"(uuid, uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_022_partners.sql
-- better-supabase module: partners
-- @bsb-block-data partners
-- @bsb-hash sha256:b0156560e9e84b2f8ab89d34e28cbb82d420a4e9dc9e474e68228e6d131a579c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('partners', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
