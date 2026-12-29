-- ==== alone: schema supabase/schemas/900_better_supabase_185_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:4ee84b9785eb0413829c29752930bb638c219940279d78f96b77c17146132f87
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
  "partner_id" uuid not null references "better_supabase"."partners" ("id") on delete cascade,
  "user_id" uuid not null,
  "role" text not null,
  "disabled_at" timestamptz,
  primary key ("partner_id", "user_id")
);

create table "better_supabase"."partner_scopes" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id") on delete cascade,
  "scope" text not null,
  "value" text not null,
  primary key ("partner_id", "scope", "value")
);
alter table "better_supabase"."partners" enable row level security;
revoke all on "better_supabase"."partners" from public, anon, authenticated;
grant all on "better_supabase"."partners" to service_role;
alter table "better_supabase"."partner_members" enable row level security;
revoke all on "better_supabase"."partner_members" from public, anon, authenticated;
grant all on "better_supabase"."partner_members" to service_role;
alter table "better_supabase"."partner_scopes" enable row level security;
revoke all on "better_supabase"."partner_scopes" from public, anon, authenticated;
grant all on "better_supabase"."partner_scopes" to service_role;

alter table "better_supabase"."organizations"
  add column partner_id uuid references "better_supabase"."partners" ("id") on delete set null;

create index organizations_partner_id_idx on "better_supabase"."organizations" (partner_id);

create or replace function "better_supabase"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not better_supabase.interactive_session() then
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
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission || ':' || coalesce(better_supabase.memo_get('partner_tenants_gen'), '');
  cached text;
  found jsonb;
begin
  if not better_supabase.interactive_session() then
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
  from "better_supabase"."organizations" t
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "better_supabase"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "better_supabase"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    
  end if;
  null;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "better_supabase"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  
  null;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
    
    perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  end if;
end;
$$;

revoke execute on function "better_supabase"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner_member"(uuid, uuid) to authenticated, service_role;



create or replace function "better_supabase"."add_partner_member"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = add_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  insert into "better_supabase"."partner_members" ("partner_id", "user_id", "role")
  values (partner, subject, role);
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."add_partner_member"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."add_partner_member"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."set_partner_member_role"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "better_supabase"."partner_members" m
  where m."partner_id" = set_partner_member_role.partner
    and m."user_id" = set_partner_member_role.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    raise exception 'That user is not an active member of the partner' using errcode = '42501', hint = 'PARTNERS_MEMBER_MISSING';
  end if;
  if previous = 'partner_owner' or role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  if previous = 'partner_owner' and role is distinct from 'partner_owner' then
    
  if (
    select count(*) from "better_supabase"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from set_partner_member_role.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  end if;
  update "better_supabase"."partner_members"
  set "role" = set_partner_member_role.role
  where "partner_id" = set_partner_member_role.partner
    and "user_id" = set_partner_member_role.subject;
  
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."set_partner_member_role"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."set_partner_member_role"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "better_supabase"."partner_members" m
  where m."partner_id" = remove_partner_member.partner
    and m."user_id" = remove_partner_member.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    return;
  end if;
  if previous = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
    
  if (
    select count(*) from "better_supabase"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from remove_partner_member.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  delete from "better_supabase"."partner_members"
  where "partner_id" = remove_partner_member.partner
    and "user_id" = remove_partner_member.subject;
  
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."remove_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."remove_partner_member"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."create_partner_tenant"(
  partner uuid,
  name text,
  slug text,
  owner_email text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  organization uuid;
  owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.organization.create')) then
    raise exception 'Not allowed to create a tenant for this partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."partners" p
    where p."id" = create_partner_tenant.partner and p."disabled_at" is null
  ) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  insert into "better_supabase"."organizations" ("name", "slug", partner_id)
  values (create_partner_tenant.name, create_partner_tenant.slug, create_partner_tenant.partner)
  returning "id" into organization;
  
  if owner_email is not null then
    select u.id into owner from auth.users u where lower(u.email) = lower(owner_email);
    if owner is null then
      raise exception 'No user has that email' using errcode = '42501', hint = 'PARTNERS_OWNER_MISSING';
    end if;
    insert into "better_supabase"."memberships" ("organization_id", "user_id", "role")
    values (organization, owner, 'owner');
  end if;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
  return organization;
end;
$$;

revoke execute on function "better_supabase"."create_partner_tenant"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_partner_tenant"(uuid, text, text, text) to authenticated, service_role;

-- Metadata only. Tenant data tables must never call partner_tenant_ids or
-- partner_can. A partner reads this fixed column set, not the organization row.
create or replace function "better_supabase"."partner_tenants"(permission text default 'partner.organization.read')
returns table (
  id uuid,
  name text,
  slug text,
  partner_id uuid,
  created_at timestamptz,
  disabled_at timestamptz,
  plan text,
  status text
)
language sql
volatile
security definer
set search_path = ''
as $$
  select
    t."id",
    t."name",
    t."slug",
    t.partner_id,
    t."created_at",
    t."disabled_at",
    null::text,
    null::text
  from "better_supabase"."organizations" t
  
  where t."id" in (
    select "better_supabase"."partner_tenant_ids"(partner_tenants.permission)
  )
$$;

revoke execute on function "better_supabase"."partner_tenants"(text) from public, anon;
grant execute on function "better_supabase"."partner_tenants"(text) to authenticated, service_role;

-- What partners declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_partners"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"partners","level":4,"operations":{"assign":"partners.assign","read":"partners.read","disable":"partners.disable"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_partners"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_partners"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_185_partners.sql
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

-- ==== with every module: schema supabase/schemas/900_better_supabase_185_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:b5b1dfd885a00a88d77c162b1863f8407dd9125743654cc78250eb5ccb4aee7a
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
  "partner_id" uuid not null references "better_supabase"."partners" ("id") on delete cascade,
  "user_id" uuid not null,
  "role" text not null,
  "disabled_at" timestamptz,
  primary key ("partner_id", "user_id")
);

create table "better_supabase"."partner_scopes" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id") on delete cascade,
  "scope" text not null,
  "value" text not null,
  primary key ("partner_id", "scope", "value")
);
alter table "better_supabase"."partners" enable row level security;
revoke all on "better_supabase"."partners" from public, anon, authenticated;
grant all on "better_supabase"."partners" to service_role;
alter table "better_supabase"."partner_members" enable row level security;
revoke all on "better_supabase"."partner_members" from public, anon, authenticated;
grant all on "better_supabase"."partner_members" to service_role;
alter table "better_supabase"."partner_scopes" enable row level security;
revoke all on "better_supabase"."partner_scopes" from public, anon, authenticated;
grant all on "better_supabase"."partner_scopes" to service_role;

alter table "better_supabase"."organizations"
  add column partner_id uuid references "better_supabase"."partners" ("id") on delete set null;

create index organizations_partner_id_idx on "better_supabase"."organizations" (partner_id);

create or replace function "better_supabase"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not better_supabase.interactive_session() then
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
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission || ':' || coalesce(better_supabase.memo_get('partner_tenants_gen'), '');
  cached text;
  found jsonb;
begin
  if not better_supabase.interactive_session() then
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
  from "better_supabase"."organizations" t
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "better_supabase"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "better_supabase"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    perform "better_supabase"."apply_support_grant_end"('partners/' || previous::text);
  end if;
  perform "better_supabase".emit_event('partner.assigned', jsonb_build_object('partnerId', assign_tenant_partner.partner, 'organizationId', assign_tenant_partner.tenant), 'partners/' || assign_tenant_partner.partner::text, (assign_tenant_partner.tenant)::text, null, 'better-supabase/partners');
  perform better_supabase.audit_event(
    event_type => 'partner.assigned',
    category => 'configuration',
    target_type => 'organization',
    record_id => assign_tenant_partner.tenant::text,
    tenant => (assign_tenant_partner.tenant)::uuid,
    metadata => jsonb_build_object('partnerId', assign_tenant_partner.partner, 'previous', previous)
  );
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  perform better_supabase.bump_authz_versions((select coalesce(array_agg(m."user_id"), '{}'::uuid[]) from "better_supabase"."partner_members" m where m."disabled_at" is null and (m."partner_id" = assign_tenant_partner.partner or m."partner_id" = previous)));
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "better_supabase"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  perform "better_supabase"."apply_support_grant_end"('partners/' || previous::text);
  perform "better_supabase".emit_event('partner.detached', jsonb_build_object('partnerId', previous, 'organizationId', detach_tenant_partner.tenant), 'partners/' || previous::text, (detach_tenant_partner.tenant)::text, null, 'better-supabase/partners');
  perform better_supabase.audit_event(
    event_type => 'partner.detached',
    category => 'configuration',
    target_type => 'organization',
    record_id => detach_tenant_partner.tenant::text,
    tenant => (detach_tenant_partner.tenant)::uuid,
    metadata => jsonb_build_object('partnerId', previous)
  );
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  perform better_supabase.bump_authz_versions((select coalesce(array_agg(m."user_id"), '{}'::uuid[]) from "better_supabase"."partner_members" m where m."partner_id" = previous and m."disabled_at" is null));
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
  perform better_supabase.audit_event(
    event_type => 'partner.disabled',
    category => 'configuration',
    target_type => 'partner',
    record_id => disable_partner.partner::text,
    metadata => jsonb_build_object('partnerId', disable_partner.partner)
  );
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  perform better_supabase.bump_authz_versions((select coalesce(array_agg(m."user_id"), '{}'::uuid[]) from "better_supabase"."partner_members" m where m."partner_id" = disable_partner.partner and m."disabled_at" is null));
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
    perform "better_supabase"."apply_support_grant_end"('partners/' || disable_partner_member.partner::text, disable_partner_member.subject);
    perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  perform better_supabase.bump_authz_versions(array[disable_partner_member.subject]::uuid[]);
  end if;
end;
$$;

revoke execute on function "better_supabase"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner_member"(uuid, uuid) to authenticated, service_role;



create or replace function "better_supabase"."add_partner_member"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = add_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  insert into "better_supabase"."partner_members" ("partner_id", "user_id", "role")
  values (partner, subject, role);
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  perform better_supabase.bump_authz_versions(array[add_partner_member.subject]::uuid[]);
  perform "better_supabase".emit_event('partner.member_added', jsonb_build_object('partnerId', add_partner_member.partner, 'userId', add_partner_member.subject, 'role', add_partner_member.role), 'partners/' || add_partner_member.partner::text, null, null, 'better-supabase/partners');
  perform better_supabase.audit_event(
    event_type => 'partner.member_added',
    category => 'membership',
    target_type => 'user',
    record_id => add_partner_member.subject::text,
    metadata => jsonb_build_object('role', add_partner_member.role)
  );
end;
$$;

revoke execute on function "better_supabase"."add_partner_member"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."add_partner_member"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."set_partner_member_role"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "better_supabase"."partner_members" m
  where m."partner_id" = set_partner_member_role.partner
    and m."user_id" = set_partner_member_role.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    raise exception 'That user is not an active member of the partner' using errcode = '42501', hint = 'PARTNERS_MEMBER_MISSING';
  end if;
  if previous = 'partner_owner' or role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  if previous = 'partner_owner' and role is distinct from 'partner_owner' then
    
  if (
    select count(*) from "better_supabase"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from set_partner_member_role.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  end if;
  update "better_supabase"."partner_members"
  set "role" = set_partner_member_role.role
  where "partner_id" = set_partner_member_role.partner
    and "user_id" = set_partner_member_role.subject;
  perform "better_supabase"."apply_support_grant_end"('partners/' || set_partner_member_role.partner::text, set_partner_member_role.subject);
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  perform better_supabase.bump_authz_versions(array[set_partner_member_role.subject]::uuid[]);
  perform "better_supabase".emit_event('partner.member_role_changed', jsonb_build_object('partnerId', set_partner_member_role.partner, 'userId', set_partner_member_role.subject, 'role', set_partner_member_role.role, 'previousRole', previous), 'partners/' || set_partner_member_role.partner::text, null, null, 'better-supabase/partners');
  perform better_supabase.audit_event(
    event_type => 'partner.member_role_changed',
    category => 'membership',
    target_type => 'user',
    record_id => set_partner_member_role.subject::text,
    metadata => jsonb_build_object('role', set_partner_member_role.role, 'previousRole', previous)
  );
end;
$$;

revoke execute on function "better_supabase"."set_partner_member_role"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."set_partner_member_role"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "better_supabase"."partner_members" m
  where m."partner_id" = remove_partner_member.partner
    and m."user_id" = remove_partner_member.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    return;
  end if;
  if previous = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
    
  if (
    select count(*) from "better_supabase"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from remove_partner_member.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  delete from "better_supabase"."partner_members"
  where "partner_id" = remove_partner_member.partner
    and "user_id" = remove_partner_member.subject;
  perform "better_supabase"."apply_support_grant_end"('partners/' || remove_partner_member.partner::text, remove_partner_member.subject);
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  perform better_supabase.bump_authz_versions(array[remove_partner_member.subject]::uuid[]);
  perform "better_supabase".emit_event('partner.member_removed', jsonb_build_object('partnerId', remove_partner_member.partner, 'userId', remove_partner_member.subject, 'role', previous), 'partners/' || remove_partner_member.partner::text, null, null, 'better-supabase/partners');
  perform better_supabase.audit_event(
    event_type => 'partner.member_removed',
    category => 'membership',
    target_type => 'user',
    record_id => remove_partner_member.subject::text,
    metadata => jsonb_build_object('role', previous)
  );
end;
$$;

revoke execute on function "better_supabase"."remove_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."remove_partner_member"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."create_partner_tenant"(
  partner uuid,
  name text,
  slug text,
  owner_email text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  organization uuid;
  owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.organization.create')) then
    raise exception 'Not allowed to create a tenant for this partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."partners" p
    where p."id" = create_partner_tenant.partner and p."disabled_at" is null
  ) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  insert into "better_supabase"."organizations" ("name", "slug", partner_id)
  values (create_partner_tenant.name, create_partner_tenant.slug, create_partner_tenant.partner)
  returning "id" into organization;
  
  if owner_email is not null then
    select u.id into owner from auth.users u where lower(u.email) = lower(owner_email);
    if owner is null then
      raise exception 'No user has that email' using errcode = '42501', hint = 'PARTNERS_OWNER_MISSING';
    end if;
    insert into "better_supabase"."memberships" ("organization_id", "user_id", "role")
    values (organization, owner, 'owner');
  end if;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  perform better_supabase.bump_authz_versions((
    select coalesce(array_agg(m."user_id"), '{}'::uuid[])
    from "better_supabase"."partner_members" m
    where m."partner_id" = create_partner_tenant.partner and m."disabled_at" is null
  ));
  perform "better_supabase".emit_event('partner.tenant_created', jsonb_build_object('partnerId', create_partner_tenant.partner, 'organizationId', organization), 'partners/' || create_partner_tenant.partner::text, (organization)::text, null, 'better-supabase/partners');
  perform better_supabase.audit_event(
    event_type => 'partner.tenant_created',
    category => 'configuration',
    target_type => 'organization',
    record_id => organization::text,
    tenant => (organization)::uuid,
    metadata => jsonb_build_object('partnerId', create_partner_tenant.partner)
  );
  return organization;
end;
$$;

revoke execute on function "better_supabase"."create_partner_tenant"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_partner_tenant"(uuid, text, text, text) to authenticated, service_role;

-- Metadata only. Tenant data tables must never call partner_tenant_ids or
-- partner_can. A partner reads this fixed column set, not the organization row.
create or replace function "better_supabase"."partner_tenants"(permission text default 'partner.organization.read')
returns table (
  id uuid,
  name text,
  slug text,
  partner_id uuid,
  created_at timestamptz,
  disabled_at timestamptz,
  plan text,
  status text
)
language sql
volatile
security definer
set search_path = ''
as $$
  select
    t."id",
    t."name",
    t."slug",
    t.partner_id,
    t."created_at",
    t."disabled_at",
    null::text,
    null::text
  from "better_supabase"."organizations" t
  
  where t."id" in (
    select "better_supabase"."partner_tenant_ids"(partner_tenants.permission)
  )
$$;

revoke execute on function "better_supabase"."partner_tenants"(text) from public, anon;
grant execute on function "better_supabase"."partner_tenants"(text) to authenticated, service_role;
create or replace function "better_supabase"."partner_audit"(
  partner uuid,
  before timestamptz default null,
  page_limit integer default 50,
  before_id bigint default null
)
returns table (
  id bigint,
  occurred_at timestamptz,
  event_type text,
  support_kind text,
  grant_ref text,
  summary text,
  actor uuid
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner_audit.partner, 'partner.auditLog.read')) then
    raise exception 'Not allowed to read this partner''s audit' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  return query
    select
      l."id",
      l."occurred_at",
      l."event_type",
      l."support_kind",
      l."grant_ref",
      l."summary",
      l."actor_id"
    from "better_supabase"."audit_events" l
    where l."grant_ref" = 'partners/' || partner_audit.partner::text
      and (partner_audit.before is null or (l."occurred_at", l."id") < (partner_audit.before, coalesce(partner_audit.before_id, 0)))
    order by 2 desc, 1 desc
    limit page_limit;
end;
$$;

revoke execute on function "better_supabase"."partner_audit"(uuid, timestamptz, integer, bigint) from public, anon;
grant execute on function "better_supabase"."partner_audit"(uuid, timestamptz, integer, bigint) to authenticated, service_role;

-- What partners declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_partners"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"partners","level":4,"operations":{"assign":"partners.assign","read":"partners.read","disable":"partners.disable"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_partners"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_partners"() to service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_185_partners.sql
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

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_185_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:7f6046130abe3288907451343e8364174f0dbe16c9794ced00d97c2c498071f5
-- Partner companies that manage tenants. Assigning a tenant, the partner permission check, and ending support sessions when a partner is disabled.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Partners. A tenant's partner changes only through assign_tenant_partner.
create table "app_private"."partners" (
  "id" uuid primary key default gen_random_uuid(),
  "name" text not null,
  "slug" text not null unique,
  "disabled_at" timestamptz
);

create table "app_private"."partner_members" (
  "partner_id" uuid not null references "app_private"."partners" ("id") on delete cascade,
  "user_id" uuid not null,
  "role" text not null,
  "disabled_at" timestamptz,
  primary key ("partner_id", "user_id")
);

create table "app_private"."partner_scopes" (
  "partner_id" uuid not null references "app_private"."partners" ("id") on delete cascade,
  "scope" text not null,
  "value" text not null,
  primary key ("partner_id", "scope", "value")
);
alter table "app_private"."partners" enable row level security;
revoke all on "app_private"."partners" from public, anon, authenticated;
grant all on "app_private"."partners" to service_role;
alter table "app_private"."partner_members" enable row level security;
revoke all on "app_private"."partner_members" from public, anon, authenticated;
grant all on "app_private"."partner_members" to service_role;
alter table "app_private"."partner_scopes" enable row level security;
revoke all on "app_private"."partner_scopes" from public, anon, authenticated;
grant all on "app_private"."partner_scopes" to service_role;

alter table "better_supabase"."organizations"
  add column partner_id uuid references "app_private"."partners" ("id") on delete set null;

create index organizations_partner_id_idx on "better_supabase"."organizations" (partner_id);

create or replace function "app_private"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not better_supabase.interactive_session() then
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
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission || ':' || coalesce(better_supabase.memo_get('partner_tenants_gen'), '');
  cached text;
  found jsonb;
begin
  if not better_supabase.interactive_session() then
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
  from "better_supabase"."organizations" t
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "app_private"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "better_supabase"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    
  end if;
  null;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "better_supabase"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  
  null;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
    
    perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  end if;
end;
$$;

revoke execute on function "app_private"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "app_private"."disable_partner_member"(uuid, uuid) to authenticated, service_role;



create or replace function "app_private"."add_partner_member"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "app_private"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "app_private"."partner_members" m
    where m."partner_id" = add_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  insert into "app_private"."partner_members" ("partner_id", "user_id", "role")
  values (partner, subject, role);
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "app_private"."add_partner_member"(uuid, uuid, text) from public, anon;
grant execute on function "app_private"."add_partner_member"(uuid, uuid, text) to authenticated, service_role;

create or replace function "app_private"."set_partner_member_role"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "app_private"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "app_private"."partner_members" m
  where m."partner_id" = set_partner_member_role.partner
    and m."user_id" = set_partner_member_role.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    raise exception 'That user is not an active member of the partner' using errcode = '42501', hint = 'PARTNERS_MEMBER_MISSING';
  end if;
  if previous = 'partner_owner' or role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "app_private"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  if previous = 'partner_owner' and role is distinct from 'partner_owner' then
    
  if (
    select count(*) from "app_private"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from set_partner_member_role.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  end if;
  update "app_private"."partner_members"
  set "role" = set_partner_member_role.role
  where "partner_id" = set_partner_member_role.partner
    and "user_id" = set_partner_member_role.subject;
  
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "app_private"."set_partner_member_role"(uuid, uuid, text) from public, anon;
grant execute on function "app_private"."set_partner_member_role"(uuid, uuid, text) to authenticated, service_role;

create or replace function "app_private"."remove_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "app_private"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "app_private"."partner_members" m
  where m."partner_id" = remove_partner_member.partner
    and m."user_id" = remove_partner_member.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    return;
  end if;
  if previous = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
    
  if (
    select count(*) from "app_private"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from remove_partner_member.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "app_private"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  delete from "app_private"."partner_members"
  where "partner_id" = remove_partner_member.partner
    and "user_id" = remove_partner_member.subject;
  
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "app_private"."remove_partner_member"(uuid, uuid) from public, anon;
grant execute on function "app_private"."remove_partner_member"(uuid, uuid) to authenticated, service_role;

create or replace function "app_private"."create_partner_tenant"(
  partner uuid,
  name text,
  slug text,
  owner_email text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  organization uuid;
  owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "app_private"."partner_can"(partner, 'partner.organization.create')) then
    raise exception 'Not allowed to create a tenant for this partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "app_private"."partners" p
    where p."id" = create_partner_tenant.partner and p."disabled_at" is null
  ) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  insert into "better_supabase"."organizations" ("name", "slug", partner_id)
  values (create_partner_tenant.name, create_partner_tenant.slug, create_partner_tenant.partner)
  returning "id" into organization;
  
  if owner_email is not null then
    select u.id into owner from auth.users u where lower(u.email) = lower(owner_email);
    if owner is null then
      raise exception 'No user has that email' using errcode = '42501', hint = 'PARTNERS_OWNER_MISSING';
    end if;
    insert into "better_supabase"."memberships" ("organization_id", "user_id", "role")
    values (organization, owner, 'owner');
  end if;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
  return organization;
end;
$$;

revoke execute on function "app_private"."create_partner_tenant"(uuid, text, text, text) from public, anon;
grant execute on function "app_private"."create_partner_tenant"(uuid, text, text, text) to authenticated, service_role;

-- Metadata only. Tenant data tables must never call partner_tenant_ids or
-- partner_can. A partner reads this fixed column set, not the organization row.
create or replace function "app_private"."partner_tenants"(permission text default 'partner.organization.read')
returns table (
  id uuid,
  name text,
  slug text,
  partner_id uuid,
  created_at timestamptz,
  disabled_at timestamptz,
  plan text,
  status text
)
language sql
volatile
security definer
set search_path = ''
as $$
  select
    t."id",
    t."name",
    t."slug",
    t.partner_id,
    t."created_at",
    t."disabled_at",
    null::text,
    null::text
  from "better_supabase"."organizations" t
  
  where t."id" in (
    select "app_private"."partner_tenant_ids"(partner_tenants.permission)
  )
$$;

revoke execute on function "app_private"."partner_tenants"(text) from public, anon;
grant execute on function "app_private"."partner_tenants"(text) to authenticated, service_role;

-- What partners declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_partners"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"partners","level":4,"operations":{"assign":"partners.assign","read":"partners.read","disable":"partners.disable"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_partners"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_partners"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_185_partners.sql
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

-- ==== api schema: schema supabase/schemas/900_better_supabase_185_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:0d61ca05a34a8567ca31fa532fb356f5b274c116592cbaa71625e46fca9b7edb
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
  "partner_id" uuid not null references "better_supabase"."partners" ("id") on delete cascade,
  "user_id" uuid not null,
  "role" text not null,
  "disabled_at" timestamptz,
  primary key ("partner_id", "user_id")
);

create table "better_supabase"."partner_scopes" (
  "partner_id" uuid not null references "better_supabase"."partners" ("id") on delete cascade,
  "scope" text not null,
  "value" text not null,
  primary key ("partner_id", "scope", "value")
);
alter table "better_supabase"."partners" enable row level security;
revoke all on "better_supabase"."partners" from public, anon, authenticated;
grant all on "better_supabase"."partners" to service_role;
alter table "better_supabase"."partner_members" enable row level security;
revoke all on "better_supabase"."partner_members" from public, anon, authenticated;
grant all on "better_supabase"."partner_members" to service_role;
alter table "better_supabase"."partner_scopes" enable row level security;
revoke all on "better_supabase"."partner_scopes" from public, anon, authenticated;
grant all on "better_supabase"."partner_scopes" to service_role;

alter table "better_supabase"."organizations"
  add column partner_id uuid references "better_supabase"."partners" ("id") on delete set null;

create index organizations_partner_id_idx on "better_supabase"."organizations" (partner_id);

create or replace function "better_supabase"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not better_supabase.interactive_session() then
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
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission || ':' || coalesce(better_supabase.memo_get('partner_tenants_gen'), '');
  cached text;
  found jsonb;
begin
  if not better_supabase.interactive_session() then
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
  from "better_supabase"."organizations" t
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "better_supabase"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "better_supabase"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    
  end if;
  null;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "better_supabase"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  
  null;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
    
    perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  end if;
end;
$$;

revoke execute on function "better_supabase"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner_member"(uuid, uuid) to authenticated, service_role;



create or replace function "better_supabase"."add_partner_member"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = add_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  insert into "better_supabase"."partner_members" ("partner_id", "user_id", "role")
  values (partner, subject, role);
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."add_partner_member"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."add_partner_member"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."set_partner_member_role"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "better_supabase"."partner_members" m
  where m."partner_id" = set_partner_member_role.partner
    and m."user_id" = set_partner_member_role.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    raise exception 'That user is not an active member of the partner' using errcode = '42501', hint = 'PARTNERS_MEMBER_MISSING';
  end if;
  if previous = 'partner_owner' or role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  if previous = 'partner_owner' and role is distinct from 'partner_owner' then
    
  if (
    select count(*) from "better_supabase"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from set_partner_member_role.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  end if;
  update "better_supabase"."partner_members"
  set "role" = set_partner_member_role.role
  where "partner_id" = set_partner_member_role.partner
    and "user_id" = set_partner_member_role.subject;
  
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."set_partner_member_role"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."set_partner_member_role"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "better_supabase"."partner_members" m
  where m."partner_id" = remove_partner_member.partner
    and m."user_id" = remove_partner_member.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    return;
  end if;
  if previous = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
    
  if (
    select count(*) from "better_supabase"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from remove_partner_member.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  delete from "better_supabase"."partner_members"
  where "partner_id" = remove_partner_member.partner
    and "user_id" = remove_partner_member.subject;
  
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."remove_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."remove_partner_member"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."create_partner_tenant"(
  partner uuid,
  name text,
  slug text,
  owner_email text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  organization uuid;
  owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.organization.create')) then
    raise exception 'Not allowed to create a tenant for this partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."partners" p
    where p."id" = create_partner_tenant.partner and p."disabled_at" is null
  ) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  insert into "better_supabase"."organizations" ("name", "slug", partner_id)
  values (create_partner_tenant.name, create_partner_tenant.slug, create_partner_tenant.partner)
  returning "id" into organization;
  
  if owner_email is not null then
    select u.id into owner from auth.users u where lower(u.email) = lower(owner_email);
    if owner is null then
      raise exception 'No user has that email' using errcode = '42501', hint = 'PARTNERS_OWNER_MISSING';
    end if;
    insert into "better_supabase"."memberships" ("organization_id", "user_id", "role")
    values (organization, owner, 'owner');
  end if;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
  return organization;
end;
$$;

revoke execute on function "better_supabase"."create_partner_tenant"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_partner_tenant"(uuid, text, text, text) to authenticated, service_role;

-- Metadata only. Tenant data tables must never call partner_tenant_ids or
-- partner_can. A partner reads this fixed column set, not the organization row.
create or replace function "better_supabase"."partner_tenants"(permission text default 'partner.organization.read')
returns table (
  id uuid,
  name text,
  slug text,
  partner_id uuid,
  created_at timestamptz,
  disabled_at timestamptz,
  plan text,
  status text
)
language sql
volatile
security definer
set search_path = ''
as $$
  select
    t."id",
    t."name",
    t."slug",
    t.partner_id,
    t."created_at",
    t."disabled_at",
    null::text,
    null::text
  from "better_supabase"."organizations" t
  
  where t."id" in (
    select "better_supabase"."partner_tenant_ids"(partner_tenants.permission)
  )
$$;

revoke execute on function "better_supabase"."partner_tenants"(text) from public, anon;
grant execute on function "better_supabase"."partner_tenants"(text) to authenticated, service_role;

-- What partners declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_partners"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"partners","level":4,"operations":{"assign":"partners.assign","read":"partners.read","disable":"partners.disable"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_partners"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_partners"() to service_role;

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

create or replace function "api"."add_partner_member"(partner uuid, subject uuid, role text)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."add_partner_member"($1, $2, $3) $$;
revoke execute on function "api"."add_partner_member"(uuid, uuid, text) from public, anon;
grant execute on function "api"."add_partner_member"(uuid, uuid, text) to authenticated, service_role;

create or replace function "api"."set_partner_member_role"(partner uuid, subject uuid, role text)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_partner_member_role"($1, $2, $3) $$;
revoke execute on function "api"."set_partner_member_role"(uuid, uuid, text) from public, anon;
grant execute on function "api"."set_partner_member_role"(uuid, uuid, text) to authenticated, service_role;

create or replace function "api"."remove_partner_member"(partner uuid, subject uuid)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."remove_partner_member"($1, $2) $$;
revoke execute on function "api"."remove_partner_member"(uuid, uuid) from public, anon;
grant execute on function "api"."remove_partner_member"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."create_partner_tenant"(partner uuid, name text, slug text, owner_email text default null)
returns uuid
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_partner_tenant"($1, $2, $3, $4) $$;
revoke execute on function "api"."create_partner_tenant"(uuid, text, text, text) from public, anon;
grant execute on function "api"."create_partner_tenant"(uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."partner_tenants"(permission text default 'partner.organization.read')
returns table (
  id uuid,
  name text,
  slug text,
  partner_id uuid,
  created_at timestamptz,
  disabled_at timestamptz,
  plan text,
  status text
)
language sql
security invoker
set search_path = ''
as $$ select * from "better_supabase"."partner_tenants"($1) $$;
revoke execute on function "api"."partner_tenants"(text) from public, anon;
grant execute on function "api"."partner_tenants"(text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_185_partners.sql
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

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_185_partners.sql
-- better-supabase module: partners
-- @bsb-block partners@1 managed
-- @bsb-hash sha256:41194c02b01663e99ff5ccdf27e9ea077a6abfe15326917a11212c2767e6b4dd
-- Partner companies that manage tenants. Assigning a tenant, the partner permission check, and ending support sessions when a partner is disabled.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Partners. A tenant's partner changes only through assign_tenant_partner.
-- better_supabase.partners is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."partners" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."partners" add column if not exists "name" text;
alter table "better_supabase"."partners" add column if not exists "slug" text;
alter table "better_supabase"."partners" add column if not exists "disabled_at" timestamptz;
create index if not exists "partners_id_idx" on "better_supabase"."partners" ("id");
create index if not exists "partners_slug_idx" on "better_supabase"."partners" ("slug");

-- better_supabase.partner_members is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."partner_members" add column if not exists "partner_id" uuid references "better_supabase"."partners" ("id") on delete cascade;
alter table "better_supabase"."partner_members" add column if not exists "user_id" uuid;
alter table "better_supabase"."partner_members" add column if not exists "role" text;
alter table "better_supabase"."partner_members" add column if not exists "disabled_at" timestamptz;
create index if not exists "partner_members_partner_id_idx" on "better_supabase"."partner_members" ("partner_id");

-- better_supabase.partner_scopes is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."partner_scopes" add column if not exists "partner_id" uuid references "better_supabase"."partners" ("id") on delete cascade;
alter table "better_supabase"."partner_scopes" add column if not exists "scope" text;
alter table "better_supabase"."partner_scopes" add column if not exists "value" text;
create index if not exists "partner_scopes_partner_id_idx" on "better_supabase"."partner_scopes" ("partner_id");
alter table "better_supabase"."partners" enable row level security;
grant all on "better_supabase"."partners" to service_role;
alter table "better_supabase"."partner_members" enable row level security;
grant all on "better_supabase"."partner_members" to service_role;
alter table "better_supabase"."partner_scopes" enable row level security;
grant all on "better_supabase"."partner_scopes" to service_role;

alter table "better_supabase"."organizations"
  add column partner_id uuid references "better_supabase"."partners" ("id") on delete set null;

create index organizations_partner_id_idx on "better_supabase"."organizations" (partner_id);

create or replace function "better_supabase"."partner_can"(partner uuid, permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not better_supabase.interactive_session() then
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
  slot text := coalesce(auth.uid()::text, '') || ':' || partner_tenant_ids.permission || ':' || coalesce(better_supabase.memo_get('partner_tenants_gen'), '');
  cached text;
  found jsonb;
begin
  if not better_supabase.interactive_session() then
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
  from "better_supabase"."organizations" t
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = assign_tenant_partner.tenant for update;
  if not found then
    raise exception 'No such tenant' using errcode = '42501', hint = 'PARTNERS_TENANT_MISSING';
  end if;
  if not exists (select 1 from "better_supabase"."partners" p where p."id" = assign_tenant_partner.partner and p."disabled_at" is null) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  update "better_supabase"."organizations" set partner_id = assign_tenant_partner.partner where "id" = assign_tenant_partner.tenant;
  if previous is not null and previous is distinct from assign_tenant_partner.partner then
    
  end if;
  null;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
  select t.partner_id into previous from "better_supabase"."organizations" t where t."id" = detach_tenant_partner.tenant for update;
  if previous is null then
    return;
  end if;
  update "better_supabase"."organizations" set partner_id = null where "id" = detach_tenant_partner.tenant;
  
  null;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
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
    
    perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  end if;
end;
$$;

revoke execute on function "better_supabase"."disable_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."disable_partner_member"(uuid, uuid) to authenticated, service_role;



create or replace function "better_supabase"."add_partner_member"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = add_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  insert into "better_supabase"."partner_members" ("partner_id", "user_id", "role")
  values (partner, subject, role);
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."add_partner_member"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."add_partner_member"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."set_partner_member_role"(partner uuid, subject uuid, role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "better_supabase"."partner_members" m
  where m."partner_id" = set_partner_member_role.partner
    and m."user_id" = set_partner_member_role.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    raise exception 'That user is not an active member of the partner' using errcode = '42501', hint = 'PARTNERS_MEMBER_MISSING';
  end if;
  if previous = 'partner_owner' or role = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  if previous = 'partner_owner' and role is distinct from 'partner_owner' then
    
  if (
    select count(*) from "better_supabase"."partner_members" m
    where m."partner_id" = set_partner_member_role.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from set_partner_member_role.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  end if;
  update "better_supabase"."partner_members"
  set "role" = set_partner_member_role.role
  where "partner_id" = set_partner_member_role.partner
    and "user_id" = set_partner_member_role.subject;
  
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."set_partner_member_role"(uuid, uuid, text) from public, anon;
grant execute on function "better_supabase"."set_partner_member_role"(uuid, uuid, text) to authenticated, service_role;

create or replace function "better_supabase"."remove_partner_member"(partner uuid, subject uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.member.manage')) then
    raise exception 'Not allowed to manage partner members' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  select m."role" into previous
  from "better_supabase"."partner_members" m
  where m."partner_id" = remove_partner_member.partner
    and m."user_id" = remove_partner_member.subject
    and m."disabled_at" is null
  for update;
  if previous is null then
    return;
  end if;
  if previous = 'partner_owner' then
    
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."is_platform"('partners.assign')) then
    raise exception 'Only a platform permission assigns or removes the owner role' using errcode = '42501', hint = 'PARTNERS_OWNER';
  end if;
    
  if (
    select count(*) from "better_supabase"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."role" = 'partner_owner'
      and m."disabled_at" is null
      and m."user_id" is distinct from remove_partner_member.subject
  ) < 1 then
    raise exception 'A partner keeps at least one owner' using errcode = '42501', hint = 'PARTNERS_LAST_OWNER';
  end if;
  else
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (
    select 1 from "better_supabase"."partner_members" m
    where m."partner_id" = remove_partner_member.partner
      and m."user_id" = auth.uid()
      and m."disabled_at" is null
      and m."role" = any ('{}'::text[])
  ) then
    raise exception 'Not allowed to assign that partner role' using errcode = '42501', hint = 'PARTNERS_ASSIGN';
  end if;
  end if;
  delete from "better_supabase"."partner_members"
  where "partner_id" = remove_partner_member.partner
    and "user_id" = remove_partner_member.subject;
  
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
end;
$$;

revoke execute on function "better_supabase"."remove_partner_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."remove_partner_member"(uuid, uuid) to authenticated, service_role;

create or replace function "better_supabase"."create_partner_tenant"(
  partner uuid,
  name text,
  slug text,
  owner_email text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  organization uuid;
  owner uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or "better_supabase"."partner_can"(partner, 'partner.organization.create')) then
    raise exception 'Not allowed to create a tenant for this partner' using errcode = '42501', hint = 'PARTNERS_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."partners" p
    where p."id" = create_partner_tenant.partner and p."disabled_at" is null
  ) then
    raise exception 'No such partner' using errcode = '42501', hint = 'PARTNERS_MISSING';
  end if;
  insert into "better_supabase"."organizations" ("name", "slug", partner_id)
  values (create_partner_tenant.name, create_partner_tenant.slug, create_partner_tenant.partner)
  returning "id" into organization;
  
  if owner_email is not null then
    select u.id into owner from auth.users u where lower(u.email) = lower(owner_email);
    if owner is null then
      raise exception 'No user has that email' using errcode = '42501', hint = 'PARTNERS_OWNER_MISSING';
    end if;
    insert into "better_supabase"."memberships" ("organization_id", "user_id", "role")
    values (organization, owner, 'owner');
  end if;
  perform better_supabase.memo_set(
    'partner_tenants_gen',
    (coalesce(nullif(better_supabase.memo_get('partner_tenants_gen'), ''), '0')::integer + 1)::text
  );
  
  null;
  return organization;
end;
$$;

revoke execute on function "better_supabase"."create_partner_tenant"(uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."create_partner_tenant"(uuid, text, text, text) to authenticated, service_role;

-- Metadata only. Tenant data tables must never call partner_tenant_ids or
-- partner_can. A partner reads this fixed column set, not the organization row.
create or replace function "better_supabase"."partner_tenants"(permission text default 'partner.organization.read')
returns table (
  id uuid,
  name text,
  slug text,
  partner_id uuid,
  created_at timestamptz,
  disabled_at timestamptz,
  plan text,
  status text
)
language sql
volatile
security definer
set search_path = ''
as $$
  select
    t."id",
    t."name",
    t."slug",
    t.partner_id,
    t."created_at",
    t."disabled_at",
    null::text,
    null::text
  from "better_supabase"."organizations" t
  
  where t."id" in (
    select "better_supabase"."partner_tenant_ids"(partner_tenants.permission)
  )
$$;

revoke execute on function "better_supabase"."partner_tenants"(text) from public, anon;
grant execute on function "better_supabase"."partner_tenants"(text) to authenticated, service_role;

-- What partners declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_partners"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"partners","level":4,"operations":{"assign":"partners.assign","read":"partners.read","disable":"partners.disable"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_partners"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_partners"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_185_partners.sql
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
