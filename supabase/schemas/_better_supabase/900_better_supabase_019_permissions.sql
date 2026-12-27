-- better-supabase module: permissions
-- @bsb-block permissions@1 managed
-- @bsb-hash sha256:da4646e8fa8526a98aed0b482466c61bf149eaa410b1150d46afe93698bd8b37
-- can(), tenant_ids_with() and is_platform(): one permission contract for policies and SQL modules, over a roles list, a role and permission catalog, an authorization provider or the app's own functions (blocks.permissions.model).
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

grant usage on schema better_supabase to supabase_auth_admin;

-- Disabled tenants and users get no permissions and no membership claims
-- (blocks.permissions.disabled; with the managed organizations module, its
-- disabled_at and deleted_at columns).
create or replace function better_supabase.tenant_disabled (
  tenant uuid
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select false
$$;

create or replace function better_supabase.user_disabled (
  user_id uuid
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select false
$$;

revoke execute on function better_supabase.tenant_disabled(uuid) from public, anon, authenticated;

revoke execute on function better_supabase.user_disabled(uuid) from public, anon, authenticated;

grant execute on function better_supabase.tenant_disabled(uuid) to service_role, supabase_auth_admin;

grant execute on function better_supabase.user_disabled(uuid) to service_role, supabase_auth_admin;

-- `*` grants every key and `prefix.*` every key under prefix.
create or replace function better_supabase.permission_matches (
  granted text,
  wanted  text
)
  returns boolean
  language sql
  immutable
  set search_path = ''
  as $$
  select granted = '*' or granted = wanted
    or (right(granted, 2) = '.*' and starts_with(wanted, left(granted, -1)))
$$;

-- True for a user's own session and for no token at all. False for an API
-- key (api_key), an OAuth client (client_id) and an act chain (an agent, a
-- delegation, support or impersonation).
create or replace function better_supabase.interactive_session()
  returns boolean
  language sql
  stable
  set search_path = ''
  as $$
  select auth.jwt() is null
    or (auth.jwt() -> 'api_key' is null
      and coalesce(auth.jwt() ->> 'client_id', '') = ''
      and auth.jwt() -> 'act' is null)
$$;

-- The permission keys only a signed-in user gets (the built-in
-- interactive-only operations, authorization.delegation.interactiveOnly and
-- blocks.permissions.interactiveOnly): cap_allows refuses them to every
-- other session, whatever its scopes.
create or replace function better_supabase.interactive_only (
  permission text
)
  returns boolean
  language sql
  immutable
  set search_path = ''
  as $$
  select coalesce(permission = any (array['impersonation.start', 'organization.delete', 'organization.transfer_ownership', 'platform.invite', 'sso.manage']::text[]), false)
$$;

-- The roles only a signed-in user grants or takes away: the organization
-- owner role. can_assign refuses them to every other session.
create or replace function better_supabase.interactive_only_role (
  role text
)
  returns boolean
  language sql
  immutable
  set search_path = ''
  as $$
  select coalesce(role = 'owner', false)
$$;

-- The permission keys an OAuth scope grants a delegated token
-- (authorization.delegation.scopes, blocks.permissions.scopes). A scope
-- without an entry grants the key with its own name.
create or replace function better_supabase.scope_permissions (
  scope text
)
  returns text[]
  language sql
  immutable
  set search_path = ''
  as $$
  select array[scope]
$$;

-- Whether the OAuth client client_id may use scope (authorization.delegation.clients,
-- blocks.permissions.clients). A client the map doesn't name uses the '*'
-- entry, or the mapped scopes when there is none, so a raw per-permission
-- scope grants a client nothing until the app lists it.
create or replace function better_supabase.client_may_use (
  client text,
  scope  text
)
  returns boolean
  language sql
  immutable
  set search_path = ''
  as $$
  select coalesce(case client
    when 'fixture-partner' then scope = any (array['members.read']::text[])
    else true
  end, false)
$$;

-- False when the token is narrower than the permission: an interactive-only
-- key outside a user's own session, a permission cap (bsb_permission_cap)
-- without the key, an API key (api_key) or a delegated token whose scopes
-- don't map to it. An API key without scopes holds no permission. True
-- for every other token, the service role included.
create or replace function better_supabase.cap_allows (
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select case
    when jwt is null then true
    when better_supabase.interactive_only(cap_allows.permission)
      and not better_supabase.interactive_session() then false
    when jsonb_typeof(cap) = 'array'
      and not exists (
        select 1 from jsonb_array_elements_text(cap) c(key)
        where better_supabase.permission_matches(c.key, cap_allows.permission)
      ) then false
    when jsonb_typeof(jwt -> 'api_key') = 'object' then exists (
      select 1
      from jsonb_array_elements_text(case jsonb_typeof(jwt -> 'api_key' -> 'scopes')
          when 'array' then jwt -> 'api_key' -> 'scopes'
          else '[]'::jsonb
        end) s(scope)
      cross join lateral unnest(better_supabase.scope_permissions(s.scope)) k(key)
      where better_supabase.permission_matches(k.key, cap_allows.permission)
    )
    when coalesce(jwt ->> 'client_id', '') = ''
      and (jwt -> 'act' is null
        or (jsonb_typeof(jwt -> 'act') = 'object'
          and jwt -> 'act' ->> 'kind' in ('support', 'impersonation'))) then true
    else exists (
      select 1
      from unnest(case jsonb_typeof(jwt -> 'scope')
          when 'string' then regexp_split_to_array(btrim(jwt ->> 'scope'), '\s+')
          when 'array' then array(select jsonb_array_elements_text(jwt -> 'scope'))
          else '{}'::text[]
        end) s(scope)
      cross join lateral unnest(better_supabase.scope_permissions(s.scope)) k(key)
      where s.scope <> ''
        and (coalesce(jwt ->> 'client_id', '') = ''
          or better_supabase.client_may_use(jwt ->> 'client_id', s.scope))
        and better_supabase.permission_matches(k.key, cap_allows.permission)
    )
  end
  from (select auth.jwt() as jwt) as token
  cross join lateral (
    select jwt -> 'bsb_permission_cap' as cap
  ) as capped
$$;

-- The permission key an operation (<module>.<action>, or a name in
-- authorization.operations) checks, after renames and the provider's table.
-- Each block's own manifest (block_manifest_<block>) holds its keys. Null for an
-- operation nobody declared, which callers refuse.
create or replace function better_supabase.operation_permission (
  op text
)
  returns text
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_name text;
  v_key text;
begin
  v_name := 'block_manifest_' || replace(split_part(op, '.', 1), '-', '_');
  if not exists (
    select 1 from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace and p.proname = v_name and p.pronargs = 0
      and p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.operation_permission(text)'))
  ) then
    return null;
  end if;
  execute pg_catalog.format('select better_supabase.%I() -> ''operations'' ->> $1', v_name)
    into v_key using substr(op, strpos(op, '.') + 1);
  return v_key;
end;
$$;

create table "better_supabase"."roles" (
  "id"  uuid primary key default gen_random_uuid(),
  "key" text not null unique
);

-- A tenant role goes in memberships, a platform role in platform assignments.
alter table "better_supabase"."roles"
  add column "scope" text not null default 'tenant';

alter table "better_supabase"."roles"
  add constraint bsb_roles_scope_check
  check ("scope" in ('tenant', 'platform'));

create table "better_supabase"."permissions" (
  "id"  uuid primary key default gen_random_uuid(),
  "key" text not null unique
);

create table "better_supabase"."role_permissions" (
  "role_id"       uuid not null references "better_supabase"."roles" on delete cascade,
  "permission_id" uuid not null references "better_supabase"."permissions" on delete cascade,
  primary key ("role_id", "permission_id")
);

create index role_permissions_permission_idx
  on "better_supabase"."role_permissions" ("permission_id");

create table "better_supabase"."permission_overrides" (
  "tenant_id"     uuid    not null,
  "role_id"       uuid    not null references "better_supabase"."roles" on delete cascade,
  "permission_id" uuid    not null references "better_supabase"."permissions" on delete cascade,
  "granted"       boolean not null,
  primary key ("tenant_id", "role_id", "permission_id")
);

create index permission_overrides_role_idx on "better_supabase"."permission_overrides" ("role_id");

create index permission_overrides_permission_idx
  on "better_supabase"."permission_overrides" ("permission_id");

create table "better_supabase"."platform_roles" (
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "role_id" uuid not null references "better_supabase"."roles" on delete cascade,
  primary key ("user_id", "role_id")
);

create index platform_roles_role_idx on "better_supabase"."platform_roles" ("role_id");

alter table "better_supabase"."roles"
  enable row level security;

revoke all on "better_supabase"."roles" from public, anon, authenticated;

grant all on "better_supabase"."roles" to service_role;

alter table "better_supabase"."permissions"
  enable row level security;

revoke all on "better_supabase"."permissions" from public, anon, authenticated;

grant all on "better_supabase"."permissions" to service_role;

alter table "better_supabase"."role_permissions"
  enable row level security;

revoke all on "better_supabase"."role_permissions" from public, anon, authenticated;

grant all on "better_supabase"."role_permissions" to service_role;

alter table "better_supabase"."permission_overrides"
  enable row level security;

revoke all on "better_supabase"."permission_overrides" from public, anon, authenticated;

grant all on "better_supabase"."permission_overrides" to service_role;

alter table "better_supabase"."platform_roles"
  enable row level security;

revoke all on "better_supabase"."platform_roles" from public, anon, authenticated;

grant all on "better_supabase"."platform_roles" to service_role;

-- The catalog is written directly by the service role, so a row trigger
-- audits it.
create trigger bsb_audit
  after insert or update or delete on better_supabase.roles
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"category":"access"}');

create trigger bsb_audit
  after insert or update or delete on better_supabase.permissions
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"category":"access"}');

create trigger bsb_audit
  after insert or update or delete on better_supabase.role_permissions
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"category":"access"}');

create trigger bsb_audit
  after insert or update or delete on better_supabase.permission_overrides
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"category":"access","tenant_column":"tenant_id"}');

create trigger bsb_audit
  after insert or update or delete on better_supabase.platform_roles
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"category":"access"}');

create or replace function better_supabase.member_can (
  member     uuid,
  tenant     uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select member is not null
    and not better_supabase.user_disabled(member)
    and not better_supabase.tenant_disabled(tenant)
    and (member is distinct from auth.uid() or better_supabase.cap_allows(member_can.permission))
    and (select better_supabase.support_kind_allows_permission(member_can.permission))
    and exists (
      select 1 from "public"."memberships" m
      where m."organization_id" = member_can.tenant and m."user_id" = member_can.member
        and exists (select 1 from "better_supabase"."permissions" p where p."key" = member_can.permission and coalesce(
      (select bool_and(o."granted") from "better_supabase"."permission_overrides" o
        where o."tenant_id" = m."organization_id"
          and o."role_id" = m."role"
          and o."permission_id" = p."id"),
      exists (select 1 from "better_supabase"."role_permissions" rp where rp."role_id" = m."role" and rp."permission_id" = p."id")
    ))
    )
$$;

-- member_can without the disabled-tenant check, for the actions a member
-- takes while the tenant waits to be purged, such as cancelling the deletion.

create or replace function better_supabase.member_can_while_deleting (
  member     uuid,
  tenant     uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select member is not null
    and not better_supabase.user_disabled(member)
    and (member is distinct from auth.uid() or better_supabase.cap_allows(member_can_while_deleting.permission))
    and (select better_supabase.support_kind_allows_permission(member_can_while_deleting.permission))
    and exists (
      select 1 from "public"."memberships" m
      where m."organization_id" = member_can_while_deleting.tenant and m."user_id" = member_can_while_deleting.member
        and exists (select 1 from "better_supabase"."permissions" p where p."key" = member_can_while_deleting.permission and coalesce(
      (select bool_and(o."granted") from "better_supabase"."permission_overrides" o
        where o."tenant_id" = m."organization_id"
          and o."role_id" = m."role"
          and o."permission_id" = p."id"),
      exists (select 1 from "better_supabase"."role_permissions" rp where rp."role_id" = m."role" and rp."permission_id" = p."id")
    ))
    )
$$;

-- The permission keys a member holds in a tenant.
create or replace function better_supabase.member_permissions (
  member uuid,
  tenant uuid
)
  returns text[]
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(array_agg(p."key" order by p."key"), '{}'::text[])
    from "better_supabase"."permissions" p
    where exists (
      select 1 from "public"."memberships" m
      where m."organization_id" = member_permissions.tenant and m."user_id" = member_permissions.member
        and coalesce(
      (select bool_and(o."granted") from "better_supabase"."permission_overrides" o
        where o."tenant_id" = m."organization_id"
          and o."role_id" = m."role"
          and o."permission_id" = p."id"),
      exists (select 1 from "better_supabase"."role_permissions" rp where rp."role_id" = m."role" and rp."permission_id" = p."id")
    )
    )
$$;

create or replace function better_supabase.platform_can (
  member     uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select member is not null
    and (platform_can.member is distinct from auth.uid() or auth.jwt() -> 'act' is null)
    and not (select better_supabase.support_platform_suppressed())
    and not better_supabase.user_disabled(member)
    and (select better_supabase.support_kind_allows_permission(platform_can.permission))
    and (member is distinct from auth.uid() or better_supabase.cap_allows(platform_can.permission))
    and (exists (
    select 1
    from "better_supabase"."platform_roles" a
    join "better_supabase"."role_permissions" rp on rp."role_id" = a."role_id"
    join "better_supabase"."permissions" p on p."id" = rp."permission_id"
    where a."user_id" = platform_can.member
      and p."key" = platform_can.permission
  ) or (platform_can.member = auth.uid() and exists (
    select 1
    from jsonb_array_elements_text(
      case when jsonb_typeof(coalesce(auth.jwt() -> 'platform_permissions', auth.jwt() -> 'app_metadata' -> 'platform_permissions')) = 'array'
        then coalesce(auth.jwt() -> 'platform_permissions', auth.jwt() -> 'app_metadata' -> 'platform_permissions')
        else '[]'::jsonb end
    ) g(key)
    where better_supabase.permission_matches(g.key, platform_can.permission)
  )))
$$;

create or replace function better_supabase.tenant_ids_with (
  permission text
)
  returns setof uuid
  language sql
  rows 1
  stable
  security definer
  set search_path = ''
  as $$
  select m."organization_id"
  from "public"."memberships" m
  where m."user_id" = (select auth.uid())
    and not better_supabase.user_disabled(auth.uid())
    and not better_supabase.tenant_disabled(m."organization_id")
    and (
    coalesce((select auth.jwt() -> 'act' ->> 'kind'), '') is distinct from 'support'
    or (select better_supabase.support_session_live())
  ) and m."organization_id"::text = coalesce((select better_supabase.support_tenant_id()), m."organization_id"::text)
    and better_supabase.cap_allows(tenant_ids_with.permission)
    and (select better_supabase.support_kind_allows_permission(tenant_ids_with.permission))
    and exists (select 1 from "better_supabase"."permissions" p where p."key" = tenant_ids_with.permission and coalesce(
      (select bool_and(o."granted") from "better_supabase"."permission_overrides" o
        where o."tenant_id" = m."organization_id"
          and o."role_id" = m."role"
          and o."permission_id" = p."id"),
      exists (select 1 from "better_supabase"."role_permissions" rp where rp."role_id" = m."role" and rp."permission_id" = p."id")
    ))
$$;

-- Why a member does or doesn't hold one key in a tenant: the answer member_can
-- gives, the roles the member holds, the granted keys that match and a reason.
create or replace function better_supabase.explain_permission (
  tenant     uuid,
  member     uuid,
  permission text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_allowed boolean;
  v_member boolean;
  v_roles jsonb;
  v_matched text[];
  v_override boolean;
  v_reason text;
begin
  if not (coalesce(auth.jwt() ->> 'role', '') = 'service_role' or explain_permission.member is not distinct from auth.uid()
    or coalesce(better_supabase.member_can(auth.uid(), explain_permission.tenant, 'members.read'), false)) then
    raise exception 'Not allowed to explain this member''s permissions' using errcode = '42501', hint = 'PERMISSIONS_FORBIDDEN';
  end if;
  v_allowed := coalesce(better_supabase.member_can(explain_permission.member, explain_permission.tenant, explain_permission.permission), false);
  select count(*) > 0, coalesce(jsonb_agg(m."role"::text), '[]'::jsonb) into v_member, v_roles
  from "public"."memberships" m
  where m."organization_id" = explain_permission.tenant and m."user_id" = explain_permission.member;
  v_matched := coalesce((
    select array_agg(k.key order by k.key)
    from unnest(better_supabase.member_permissions(explain_permission.member, explain_permission.tenant)) k(key)
    where better_supabase.permission_matches(k.key, explain_permission.permission)
  ), '{}'::text[]);
  v_override := (select bool_and(ov."granted") from "better_supabase"."permission_overrides" ov
        join "better_supabase"."permissions" p on p."id" = ov."permission_id"
        join "public"."memberships" m on m."organization_id" = explain_permission.tenant and m."user_id" = explain_permission.member and m."role" = ov."role_id"
        where ov."tenant_id" = explain_permission.tenant
          and p."key" = explain_permission.permission);
  v_reason := case
    when v_allowed then case when v_override is true then 'granted_by_override' else 'granted_by_role' end
    when better_supabase.user_disabled(explain_permission.member) then 'member_disabled'
    when better_supabase.tenant_disabled(explain_permission.tenant) then 'organization_disabled'
    when not v_member then 'not_a_member'
    when v_override is false then 'denied_by_override'
    when (explain_permission.member is distinct from auth.uid() or better_supabase.cap_allows(explain_permission.permission)) is not true then 'not_in_scope'
    else 'role_lacks_key'
  end;
  return jsonb_build_object(
    'permission', explain_permission.permission,
    'userId', explain_permission.member,
    'organizationId', explain_permission.tenant,
    'allowed', v_allowed,
    'reason', v_reason,
    'roles', v_roles,
    'matchedBy', to_jsonb(v_matched),
    'override', v_override
  );
end;
$$;

revoke execute on function better_supabase.explain_permission(uuid, uuid, text) from public, anon;

grant execute
  on function better_supabase.explain_permission(uuid, uuid, text)
  to authenticated, service_role;

-- Members assign roles up to their own permissions: every key the role
-- grants must be one the member holds in the tenant.
create or replace function better_supabase.can_assign_as (
  member uuid,
  tenant uuid,
  role   text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select member is not null
    and exists (
      select 1 from "public"."memberships" m
      where m."organization_id" = can_assign_as.tenant and m."user_id" = can_assign_as.member
    )
      and exists (
        select 1 from "better_supabase"."roles" r
        where r."id"::text = can_assign_as.role and r."scope"::text = 'tenant'
      )
    and not exists (
      select 1
        from (
          select r."id" as "role", can_assign_as.tenant as "organization_id"
          from "better_supabase"."roles" r
          where r."id"::text = can_assign_as.role
        ) m
        cross join "better_supabase"."permissions" p
        cross join lateral (select p."key" as key) k
        where coalesce(
      (select bool_and(o."granted") from "better_supabase"."permission_overrides" o
        where o."tenant_id" = m."organization_id"
          and o."role_id" = m."role"
          and o."permission_id" = p."id"),
      exists (select 1 from "better_supabase"."role_permissions" rp where rp."role_id" = m."role" and rp."permission_id" = p."id")
    )
        and not coalesce(better_supabase.member_can(can_assign_as.member, can_assign_as.tenant, k.key), false)
    )
$$;

create or replace function better_supabase.can_assign (
  tenant uuid,
  role   text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(auth.jwt() ->> 'role', '') = 'service_role' or ((better_supabase.interactive_session() or not better_supabase.interactive_only_role(can_assign.role)) and better_supabase.can_assign_as(auth.uid(), can_assign.tenant, can_assign.role))
$$;

-- A platform role is assignable by a member who holds every key it grants.
create or replace function better_supabase.platform_can_assign (
  member uuid,
  role   text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select member is not null
    and exists (
      select 1 from "better_supabase"."roles" r
      where r."id"::text = platform_can_assign.role and r."scope"::text = 'platform'
    )
    and not exists (
      select 1
      from "better_supabase"."role_permissions" rp
      join "better_supabase"."permissions" p on p."id" = rp."permission_id"
      where rp."role_id"::text = platform_can_assign.role
        and not coalesce(better_supabase.platform_can(platform_can_assign.member, p."key"), false)
    )
$$;

revoke execute
  on function better_supabase.platform_can_assign(uuid, text)
  from public, anon, authenticated;

grant execute on function better_supabase.platform_can_assign(uuid, text) to service_role;

create or replace function better_supabase.permission_claims (
  user_id uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_object_agg(m."organization_id"::text, to_jsonb(better_supabase.member_permissions(m."user_id", m."organization_id"))), '{}'::jsonb)
  from "public"."memberships" m
  where m."user_id" = permission_claims.user_id
    and not better_supabase.user_disabled(permission_claims.user_id)
    and not better_supabase.tenant_disabled(m."organization_id")
$$;

-- The access contract. Policies and SQL modules call these, never a model's
-- tables, so the model can change without touching them. In a policy, use
-- the set as an array, which runs once per statement and can use the tenant
-- index (`in (select ...)` can't):
--   using (organization_id = any(array(select better_supabase.tenant_ids_with('invoices.read'))))
-- can() with a column argument runs once per row, even inside (select ...);
-- keep it for checks on one row and inside functions.
create or replace function better_supabase.can (
  scope      text,
  scope_id   uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security definer
  cost 1000
  set search_path = ''
  as $$
  select case
    when can.scope = 'platform' then coalesce(better_supabase.platform_can(auth.uid(), can.permission), false)
    when can.scope in ('organization', 'tenant') then coalesce(better_supabase.member_can(auth.uid(), can.scope_id, can.permission), false)
      and (
    coalesce((select auth.jwt() -> 'act' ->> 'kind'), '') is distinct from 'support'
    or (select better_supabase.support_session_live())
  ) and can.scope_id::text = coalesce((select better_supabase.support_tenant_id()), can.scope_id::text)
    else false
  end
$$;

-- can() for minting: whether the caller could hold the permission on some
-- row, through a share or a row condition as well as a role. The api-keys
-- module refuses a key scope the creator can't reach.
create or replace function better_supabase.can_reach (
  scope      text,
  scope_id   uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security definer
  cost 1000
  set search_path = ''
  as $$
  select better_supabase.can(can_reach.scope, can_reach.scope_id, can_reach.permission)
$$;

-- The same question for another user, for checks such as an inviter's
-- authority at accept time. Null when the model can't answer for others.
create or replace function better_supabase.can_user (
  member     uuid,
  scope      text,
  scope_id   uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select case
    when can_user.scope = 'platform' then better_supabase.platform_can(can_user.member, can_user.permission)
    when can_user.scope in ('organization', 'tenant') then better_supabase.member_can(can_user.member, can_user.scope_id, can_user.permission)
    else false
  end
$$;

create or replace function better_supabase.is_platform (
  permission text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(better_supabase.platform_can(auth.uid(), is_platform.permission), false)
$$;

-- { [tenant]: permission keys } for one tenant, the active one; {} without a
-- tenant or when the model can't answer.
create or replace function better_supabase.permission_claims (
  user_id uuid,
  tenant  uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select case
    when permission_claims.tenant is null then '{}'::jsonb
    else coalesce(jsonb_strip_nulls(jsonb_build_object(permission_claims.tenant::text, to_jsonb(better_supabase.member_permissions(permission_claims.user_id, permission_claims.tenant)))), '{}'::jsonb)
  end
$$;

-- The caller's permission keys in a tenant, for client checks. With keys,
-- the ones can() grants: every model answers, including a provider and
-- delegated tokens. Without them, the keys the model lists for the member,
-- wildcards as granted (the custom model lists none).
create or replace function better_supabase.my_permissions (
  tenant uuid,
  keys   text[] default null
)
  returns text[]
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select case
    when auth.uid() is null or my_permissions.tenant is null then '{}'::text[]
    when my_permissions.keys is not null then coalesce((
      select array_agg(distinct k order by k)
      from unnest(my_permissions.keys) as k
      where better_supabase.can('tenant', my_permissions.tenant, k)
    ), '{}'::text[])
    when better_supabase.tenant_disabled(my_permissions.tenant) then '{}'::text[]
    else coalesce((
      select array_agg(distinct p order by p)
      from unnest(better_supabase.member_permissions(auth.uid(), my_permissions.tenant)) as p
      where better_supabase.cap_allows(p)
    ), '{}'::text[])
  end
$$;

-- Compact permissions for the caller: keys once, then a bitset per tenant.
create or replace function better_supabase.permission_bitset (
  all_keys text[],
  held     text[]
)
  returns text
  language plpgsql
  immutable
  set search_path = ''
  as $$
declare
  width integer := ceil(coalesce(cardinality(all_keys), 0) / 8.0);
  bytes bytea;
  i integer;
  slot integer;
  value integer;
begin
  if width < 1 then
    return '';
  end if;
  bytes := decode(repeat('00', width), 'hex');
  if held is null then
    return translate(rtrim(encode(bytes, 'base64'), '='), E'+/\n', '-_');
  end if;
  for i in 1 .. coalesce(cardinality(all_keys), 0) loop
    if all_keys[i] = any (held) then
      slot := (i - 1) / 8;
      value := get_byte(bytes, slot) | (1 << ((i - 1) % 8));
      bytes := set_byte(bytes, slot, value);
    end if;
  end loop;
  return translate(rtrim(encode(bytes, 'base64'), '='), E'+/\n', '-_');
end;
$$;

revoke execute
  on function better_supabase.permission_bitset(text[], text[])
  from public, anon, authenticated;

create or replace function better_supabase.bootstrap_permissions()
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  with keys as (
    select coalesce(array_agg(distinct key order by key), '{}'::text[]) as keys
    from better_supabase.member_organization_ids(null) as tenant(id),
      lateral unnest(better_supabase.member_permissions(auth.uid(), tenant.id)) as key
    where auth.uid() is not null
  )
  select case
    when auth.uid() is null then jsonb_build_object(
      'apiVersion', 1, 'form', 'compact', 'keys', '[]'::jsonb, 'tenants', '{}'::jsonb
    )
    else jsonb_build_object(
      'apiVersion', 1,
      'form', 'compact',
      'keys', to_jsonb(keys.keys),
      'tenants', coalesce((
        select jsonb_object_agg(
          tenant.id::text,
          better_supabase.permission_bitset(
            keys.keys,
            better_supabase.member_permissions(auth.uid(), tenant.id)
          )
        )
        from better_supabase.member_organization_ids(null) as tenant(id)
      ), '{}'::jsonb)
    )
  end
  from keys
$$;

revoke execute on function better_supabase.bootstrap_permissions() from public, anon;

grant execute on function better_supabase.bootstrap_permissions() to authenticated;

-- { [tenant]: { h: catalog hash, b: bitset } } for one tenant, the active one.
create or replace function better_supabase.permission_claims_bitset (
  user_id uuid,
  tenant  uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  with catalog as (
    select coalesce(array_agg(c."key" order by c."key" collate "C"), '{}'::text[]) as keys
    from "better_supabase"."permissions" c
  )
  select case
    when permission_claims_bitset.tenant is null then '{}'::jsonb
    else jsonb_build_object(
      permission_claims_bitset.tenant::text,
      jsonb_build_object(
        'h', left(md5(array_to_string(catalog.keys, E'\n')), 8),
        'b', better_supabase.permission_bitset(
          catalog.keys,
          better_supabase.member_permissions(permission_claims_bitset.user_id, permission_claims_bitset.tenant)
        )
      )
    )
  end
  from catalog
$$;

-- The tenant roles of the catalog with their keys in one tenant: the role's
-- defaults, the keys after this tenant's overrides, the overrides and how many
-- members hold the role.
create or replace function "better_supabase"."list_roles" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.member_can(auth.uid(), list_roles.tenant, 'members.read'), false)) then
    raise exception 'Not allowed to read roles' using errcode = '42501', hint = 'PERMISSIONS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', r."id",
      'key', r."key",
      'members', (select count(*) from "public"."memberships" mm where mm."organization_id" = list_roles.tenant and mm."role" = r."id"),
      'default_permissions', coalesce((
        select jsonb_agg(p."key" order by p."key")
        from "better_supabase"."role_permissions" x join "better_supabase"."permissions" p on p."id" = x."permission_id"
        where x."role_id" = r."id"
      ), '[]'::jsonb),
      'permissions', coalesce((
        select jsonb_agg(p."key" order by p."key")
        from "better_supabase"."permissions" p
        where coalesce(
          (select bool_and(ov."granted") from "better_supabase"."permission_overrides" ov
            where ov."tenant_id" = list_roles.tenant and ov."role_id" = r."id" and ov."permission_id" = p."id"),
          exists (select 1 from "better_supabase"."role_permissions" x where x."role_id" = r."id" and x."permission_id" = p."id")
        )
      ), '[]'::jsonb),
      'overrides', coalesce((
        select jsonb_agg(jsonb_build_object('permission', p."key", 'granted', ov."granted") order by p."key")
        from "better_supabase"."permission_overrides" ov join "better_supabase"."permissions" p on p."id" = ov."permission_id"
        where ov."tenant_id" = list_roles.tenant and ov."role_id" = r."id"
      ), '[]'::jsonb)
    ) order by r."key")
    from "better_supabase"."roles" r
    where true and r."scope"::text = 'tenant'
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."list_roles"(uuid) from public, anon;

grant execute on function "better_supabase"."list_roles"(uuid) to authenticated, service_role;

-- Grants (true) or denies (false) one key to a role in one tenant; null
-- clears the override, so the role's default applies again. Members change
-- only roles they could assign, and only keys they hold themselves.
-- Errors carry a code in the hint: PERMISSIONS_FORBIDDEN, PERMISSIONS_ROLE_UNKNOWN,
-- PERMISSIONS_KEY_UNKNOWN, PERMISSIONS_ROLE_CEILING, PERMISSIONS_KEY_CEILING,
-- PERMISSIONS_SELF_LOCKOUT.
create or replace function "better_supabase"."set_permission_override" (
  tenant     uuid,
  role       text,
  permission text,
  granted    boolean
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_role uuid;
  v_permission uuid;
  v_service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (v_service or coalesce(better_supabase.member_can(auth.uid(), tenant, 'roles.manage'), false)) then
    raise exception 'Not allowed to change role permissions' using errcode = '42501', hint = 'PERMISSIONS_FORBIDDEN';
  end if;
  select r."id" into v_role from "better_supabase"."roles" r
  where (r."id"::text = role or r."key" = role) and r."scope"::text = 'tenant';
  if v_role is null then
    raise exception 'Unknown role' using errcode = 'P0002', hint = 'PERMISSIONS_ROLE_UNKNOWN';
  end if;
  select p."id" into v_permission from "better_supabase"."permissions" p where p."key" = permission;
  if v_permission is null then
    raise exception 'Unknown permission' using errcode = 'P0002', hint = 'PERMISSIONS_KEY_UNKNOWN';
  end if;
  if not v_service then
    if not better_supabase.can_assign(tenant, v_role::text) then
      raise exception 'That role is above your own' using errcode = '42501', hint = 'PERMISSIONS_ROLE_CEILING';
    end if;
    if not coalesce(better_supabase.member_can(auth.uid(), tenant, permission), false) then
      raise exception 'You can only change keys you hold' using errcode = '42501', hint = 'PERMISSIONS_KEY_CEILING';
    end if;
    if granted is distinct from true and permission = 'roles.manage' and exists (
      select 1 from "public"."memberships" mm where mm."organization_id" = tenant and mm."user_id" = auth.uid() and mm."role" = v_role
    ) then
      raise exception 'You cannot take this key from your own role' using errcode = '42501', hint = 'PERMISSIONS_SELF_LOCKOUT';
    end if;
  end if;
  if granted is null then
    delete from "better_supabase"."permission_overrides" ov
    where ov."tenant_id" = tenant and ov."role_id" = v_role and ov."permission_id" = v_permission;
  else
    insert into "better_supabase"."permission_overrides" ("tenant_id", "role_id", "permission_id", "granted")
    values (tenant, v_role, v_permission, granted)
    on conflict ("tenant_id", "role_id", "permission_id") do update set "granted" = excluded."granted";
  end if;
  return (select jsonb_build_object(
      'id', r."id",
      'key', r."key",
      'members', (select count(*) from "public"."memberships" mm where mm."organization_id" = set_permission_override.tenant and mm."role" = r."id"),
      'default_permissions', coalesce((
        select jsonb_agg(p."key" order by p."key")
        from "better_supabase"."role_permissions" x join "better_supabase"."permissions" p on p."id" = x."permission_id"
        where x."role_id" = r."id"
      ), '[]'::jsonb),
      'permissions', coalesce((
        select jsonb_agg(p."key" order by p."key")
        from "better_supabase"."permissions" p
        where coalesce(
          (select bool_and(ov."granted") from "better_supabase"."permission_overrides" ov
            where ov."tenant_id" = set_permission_override.tenant and ov."role_id" = r."id" and ov."permission_id" = p."id"),
          exists (select 1 from "better_supabase"."role_permissions" x where x."role_id" = r."id" and x."permission_id" = p."id")
        )
      ), '[]'::jsonb),
      'overrides', coalesce((
        select jsonb_agg(jsonb_build_object('permission', p."key", 'granted', ov."granted") order by p."key")
        from "better_supabase"."permission_overrides" ov join "better_supabase"."permissions" p on p."id" = ov."permission_id"
        where ov."tenant_id" = set_permission_override.tenant and ov."role_id" = r."id"
      ), '[]'::jsonb)
    ) from "better_supabase"."roles" r where r."id" = v_role);
end;
$$;

revoke execute
  on function "better_supabase"."set_permission_override"(uuid, text, text, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."set_permission_override"(uuid, text, text, boolean)
  to authenticated, service_role;

revoke execute on function better_supabase.permission_matches(text, text) from public;

grant execute
  on function better_supabase.permission_matches(text, text)
  to anon, authenticated, service_role;

revoke execute on function better_supabase.scope_permissions(text) from public;

grant execute
  on function better_supabase.scope_permissions(text)
  to anon, authenticated, service_role;

revoke execute on function better_supabase.client_may_use(text, text) from public;

grant execute
  on function better_supabase.client_may_use(text, text)
  to anon, authenticated, service_role;

revoke execute on function better_supabase.cap_allows(text) from public;

grant execute on function better_supabase.cap_allows(text) to anon, authenticated, service_role;

revoke execute on function better_supabase.interactive_session() from public;

grant execute on function better_supabase.interactive_session() to anon, authenticated, service_role;

revoke execute on function better_supabase.interactive_only(text) from public;

grant execute
  on function better_supabase.interactive_only(text)
  to anon, authenticated, service_role;

revoke execute on function better_supabase.interactive_only_role(text) from public;

grant execute
  on function better_supabase.interactive_only_role(text)
  to anon, authenticated, service_role;

revoke execute on function better_supabase.operation_permission(text) from public;

grant execute
  on function better_supabase.operation_permission(text)
  to anon, authenticated, service_role;

revoke execute on function better_supabase.can(text, uuid, text) from public;

grant execute on function better_supabase.can(text, uuid, text) to anon, authenticated, service_role;

revoke execute on function better_supabase.can_reach(text, uuid, text) from public;

grant execute
  on function better_supabase.can_reach(text, uuid, text)
  to anon, authenticated, service_role;

revoke execute on function better_supabase.tenant_ids_with(text) from public;

grant execute on function better_supabase.tenant_ids_with(text) to anon, authenticated, service_role;

revoke execute on function better_supabase.is_platform(text) from public;

grant execute on function better_supabase.is_platform(text) to anon, authenticated, service_role;

revoke execute on function better_supabase.can_assign(uuid, text) from public;

grant execute
  on function better_supabase.can_assign(uuid, text)
  to anon, authenticated, service_role;

revoke execute on function better_supabase.my_permissions(uuid, text[]) from public;

grant execute
  on function better_supabase.my_permissions(uuid, text[])
  to anon, authenticated, service_role;

revoke execute
  on function better_supabase.member_can(uuid, uuid, text)
  from public, anon, authenticated;

grant execute
  on function better_supabase.member_can(uuid, uuid, text)
  to service_role, supabase_auth_admin;

revoke execute
  on function better_supabase.member_can_while_deleting(uuid, uuid, text)
  from public, anon, authenticated;

grant execute
  on function better_supabase.member_can_while_deleting(uuid, uuid, text)
  to service_role, supabase_auth_admin;

revoke execute
  on function better_supabase.member_permissions(uuid, uuid)
  from public, anon, authenticated;

grant execute
  on function better_supabase.member_permissions(uuid, uuid)
  to service_role, supabase_auth_admin;

revoke execute on function better_supabase.platform_can(uuid, text) from public, anon, authenticated;

grant execute
  on function better_supabase.platform_can(uuid, text)
  to service_role, supabase_auth_admin;

revoke execute
  on function better_supabase.can_user(uuid, text, uuid, text)
  from public, anon, authenticated;

grant execute
  on function better_supabase.can_user(uuid, text, uuid, text)
  to service_role, supabase_auth_admin;

revoke execute on function better_supabase.permission_claims(uuid) from public, anon, authenticated;

grant execute
  on function better_supabase.permission_claims(uuid)
  to service_role, supabase_auth_admin;

revoke execute
  on function better_supabase.permission_claims(uuid, uuid)
  from public, anon, authenticated;

grant execute
  on function better_supabase.permission_claims(uuid, uuid)
  to service_role, supabase_auth_admin;

revoke execute
  on function better_supabase.permission_claims_bitset(uuid, uuid)
  from public, anon, authenticated;

grant execute
  on function better_supabase.permission_claims_bitset(uuid, uuid)
  to service_role, supabase_auth_admin;

revoke execute
  on function better_supabase.can_assign_as(uuid, uuid, text)
  from public, anon, authenticated;

grant execute
  on function better_supabase.can_assign_as(uuid, uuid, text)
  to service_role, supabase_auth_admin;

-- The permission claim: { [tenant id]: permission keys }, for the access
-- token hook when the app checks permissions from the token. Write the
-- active tenant only, and mark the claim truncated when it outgrows the
-- token budget, so readers ask the database instead:
--   declare
--     tenant text := event #>> '{claims,app_metadata,tenant_id}';
--     keys jsonb := better_supabase.permission_claims((event ->> 'user_id')::uuid, tenant::uuid);
--   begin
--     if octet_length(keys::text) > 2048 then
--       event := jsonb_set(event, '{claims,permissions_truncated}', 'true');
--       keys := '{}'::jsonb;
--     end if;
--     return jsonb_set(event, '{claims,permissions}', keys);

-- What permissions declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_permissions"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"permissions","level":2,"operations":{"listRoles":"members.read","setOverride":"roles.manage","explain":"members.read"},"tables":[
  {"name":"better_supabase.permission_overrides","table":"\"better_supabase\".\"permission_overrides\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.platform_roles","table":"\"better_supabase\".\"platform_roles\"","user":"user_id","restore":false}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_permissions"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_permissions"() to service_role;

-- blocks.permissions.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."tenant_disabled" (
  tenant uuid
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."tenant_disabled"($1) $$;

revoke execute on function "api"."tenant_disabled"(uuid) from public, anon, authenticated;

grant execute on function "api"."tenant_disabled"(uuid) to service_role;

create or replace function "api"."user_disabled" (
  user_id uuid
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."user_disabled"($1) $$;

revoke execute on function "api"."user_disabled"(uuid) from public, anon, authenticated;

grant execute on function "api"."user_disabled"(uuid) to service_role;

create or replace function "api"."explain_permission" (
  tenant     uuid,
  member     uuid,
  permission text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."explain_permission"($1, $2, $3) $$;

revoke execute on function "api"."explain_permission"(uuid, uuid, text) from public, anon;

grant execute
  on function "api"."explain_permission"(uuid, uuid, text)
  to authenticated, service_role;

create or replace function "api"."platform_can_assign" (
  member uuid,
  role   text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."platform_can_assign"($1, $2) $$;

revoke execute on function "api"."platform_can_assign"(uuid, text) from public, anon, authenticated;

grant execute on function "api"."platform_can_assign"(uuid, text) to service_role;

create or replace function "api"."bootstrap_permissions"()
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."bootstrap_permissions"() $$;

revoke execute on function "api"."bootstrap_permissions"() from public, anon, service_role;

grant execute on function "api"."bootstrap_permissions"() to authenticated;

create or replace function "api"."list_roles" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_roles"($1) $$;

revoke execute on function "api"."list_roles"(uuid) from public, anon;

grant execute on function "api"."list_roles"(uuid) to authenticated, service_role;

create or replace function "api"."set_permission_override" (
  tenant     uuid,
  role       text,
  permission text,
  granted    boolean
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_permission_override"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."set_permission_override"(uuid, text, text, boolean)
  from public, anon;

grant execute
  on function "api"."set_permission_override"(uuid, text, text, boolean)
  to authenticated, service_role;

create or replace function "api"."permission_matches" (
  granted text,
  wanted  text
)
  returns boolean
  language sql
  immutable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."permission_matches"($1, $2) $$;

revoke execute on function "api"."permission_matches"(text, text) from public;

grant execute
  on function "api"."permission_matches"(text, text)
  to anon, authenticated, service_role;

create or replace function "api"."scope_permissions" (
  scope text
)
  returns text[]
  language sql
  immutable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."scope_permissions"($1) $$;

revoke execute on function "api"."scope_permissions"(text) from public;

grant execute on function "api"."scope_permissions"(text) to anon, authenticated, service_role;

create or replace function "api"."client_may_use" (
  client text,
  scope  text
)
  returns boolean
  language sql
  immutable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."client_may_use"($1, $2) $$;

revoke execute on function "api"."client_may_use"(text, text) from public;

grant execute on function "api"."client_may_use"(text, text) to anon, authenticated, service_role;

create or replace function "api"."cap_allows" (
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."cap_allows"($1) $$;

revoke execute on function "api"."cap_allows"(text) from public;

grant execute on function "api"."cap_allows"(text) to anon, authenticated, service_role;

create or replace function "api"."interactive_session"()
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."interactive_session"() $$;

revoke execute on function "api"."interactive_session"() from public;

grant execute on function "api"."interactive_session"() to anon, authenticated, service_role;

create or replace function "api"."interactive_only" (
  permission text
)
  returns boolean
  language sql
  immutable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."interactive_only"($1) $$;

revoke execute on function "api"."interactive_only"(text) from public;

grant execute on function "api"."interactive_only"(text) to anon, authenticated, service_role;

create or replace function "api"."interactive_only_role" (
  role text
)
  returns boolean
  language sql
  immutable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."interactive_only_role"($1) $$;

revoke execute on function "api"."interactive_only_role"(text) from public;

grant execute on function "api"."interactive_only_role"(text) to anon, authenticated, service_role;

create or replace function "api"."operation_permission" (
  op text
)
  returns text
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."operation_permission"($1) $$;

revoke execute on function "api"."operation_permission"(text) from public;

grant execute on function "api"."operation_permission"(text) to anon, authenticated, service_role;

create or replace function "api"."can" (
  scope      text,
  scope_id   uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."can"($1, $2, $3) $$;

revoke execute on function "api"."can"(text, uuid, text) from public;

grant execute on function "api"."can"(text, uuid, text) to anon, authenticated, service_role;

create or replace function "api"."can_reach" (
  scope      text,
  scope_id   uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."can_reach"($1, $2, $3) $$;

revoke execute on function "api"."can_reach"(text, uuid, text) from public;

grant execute on function "api"."can_reach"(text, uuid, text) to anon, authenticated, service_role;

create or replace function "api"."tenant_ids_with" (
  permission text
)
  returns setof uuid
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select * from "better_supabase"."tenant_ids_with"($1) $$;

revoke execute on function "api"."tenant_ids_with"(text) from public;

grant execute on function "api"."tenant_ids_with"(text) to anon, authenticated, service_role;

create or replace function "api"."is_platform" (
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."is_platform"($1) $$;

revoke execute on function "api"."is_platform"(text) from public;

grant execute on function "api"."is_platform"(text) to anon, authenticated, service_role;

create or replace function "api"."can_assign" (
  tenant uuid,
  role   text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."can_assign"($1, $2) $$;

revoke execute on function "api"."can_assign"(uuid, text) from public;

grant execute on function "api"."can_assign"(uuid, text) to anon, authenticated, service_role;

create or replace function "api"."my_permissions" (
  tenant uuid,
  keys   text[] default null
)
  returns text[]
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."my_permissions"($1, $2) $$;

revoke execute on function "api"."my_permissions"(uuid, text[]) from public;

grant execute on function "api"."my_permissions"(uuid, text[]) to anon, authenticated, service_role;

create or replace function "api"."member_can" (
  member     uuid,
  tenant     uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."member_can"($1, $2, $3) $$;

revoke execute on function "api"."member_can"(uuid, uuid, text) from public, anon, authenticated;

grant execute on function "api"."member_can"(uuid, uuid, text) to service_role;

create or replace function "api"."member_can_while_deleting" (
  member     uuid,
  tenant     uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."member_can_while_deleting"($1, $2, $3) $$;

revoke execute
  on function "api"."member_can_while_deleting"(uuid, uuid, text)
  from public, anon, authenticated;

grant execute on function "api"."member_can_while_deleting"(uuid, uuid, text) to service_role;

create or replace function "api"."member_permissions" (
  member uuid,
  tenant uuid
)
  returns text[]
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."member_permissions"($1, $2) $$;

revoke execute on function "api"."member_permissions"(uuid, uuid) from public, anon, authenticated;

grant execute on function "api"."member_permissions"(uuid, uuid) to service_role;

create or replace function "api"."platform_can" (
  member     uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."platform_can"($1, $2) $$;

revoke execute on function "api"."platform_can"(uuid, text) from public, anon, authenticated;

grant execute on function "api"."platform_can"(uuid, text) to service_role;

create or replace function "api"."can_user" (
  member     uuid,
  scope      text,
  scope_id   uuid,
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."can_user"($1, $2, $3, $4) $$;

revoke execute on function "api"."can_user"(uuid, text, uuid, text) from public, anon, authenticated;

grant execute on function "api"."can_user"(uuid, text, uuid, text) to service_role;

create or replace function "api"."permission_claims" (
  user_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."permission_claims"($1) $$;

revoke execute on function "api"."permission_claims"(uuid) from public, anon, authenticated;

grant execute on function "api"."permission_claims"(uuid) to service_role;

create or replace function "api"."permission_claims" (
  user_id uuid,
  tenant  uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."permission_claims"($1, $2) $$;

revoke execute on function "api"."permission_claims"(uuid, uuid) from public, anon, authenticated;

grant execute on function "api"."permission_claims"(uuid, uuid) to service_role;

create or replace function "api"."permission_claims_bitset" (
  user_id uuid,
  tenant  uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."permission_claims_bitset"($1, $2) $$;

revoke execute
  on function "api"."permission_claims_bitset"(uuid, uuid)
  from public, anon, authenticated;

grant execute on function "api"."permission_claims_bitset"(uuid, uuid) to service_role;

create or replace function "api"."can_assign_as" (
  member uuid,
  tenant uuid,
  role   text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."can_assign_as"($1, $2, $3) $$;

revoke execute on function "api"."can_assign_as"(uuid, uuid, text) from public, anon, authenticated;

grant execute on function "api"."can_assign_as"(uuid, uuid, text) to service_role;
