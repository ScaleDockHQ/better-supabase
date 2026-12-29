-- better-supabase module: memberships
-- @bsb-block memberships@3 managed
-- @bsb-hash sha256:51e68a95e8c1f4b9ec44ed013d0cc824d2ce0950d3d76ae08f3a059e0e6c4862
-- Memberships with roles, member_organization_ids() and has_organization_role() for RLS policies, and membership_claims() for the access token hook. Adopt an existing memberships table through blocks.memberships.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

grant usage on schema better_supabase to supabase_auth_admin;

set check_function_bodies = off;

-- large_app.organization_users is the app's table, and it has every column this block needs.
-- large_app.organization_users already has an index on (user_id), so this block adds none.
alter table "large_app"."organization_users"
  add column if not exists "updated_at" timestamptz not null default now();

create trigger bsb_updated_at
  before update on "large_app"."organization_users"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

alter table "large_app"."organization_users"
  add column if not exists "last_used_at" timestamptz;

alter table "large_app"."organization_users"
  enable row level security;

grant select on "large_app"."organization_users" to authenticated;

grant all on "large_app"."organization_users" to service_role;

-- blocks.memberships.options.roleThrough.where names the tenant roles. Every
-- write to "large_app"."organization_users" stores one of them, whoever writes it: a client policy, the
-- service role or an admin connection.
create or replace function "better_supabase"."membership_role_scope"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if new."role_id" is not null and not exists (
    select 1 from "large_app"."roles" r
    where r."id"::text = new."role_id"::text and (r.scope = 'organization')
  ) then
    raise exception 'Role % is not a tenant role', new."role_id"
      using errcode = '23514', hint = 'MEMBERSHIP_ROLE_SCOPE';
  end if;
  return new;
end;
$$;

revoke execute
  on function "better_supabase"."membership_role_scope"()
  from public, anon, authenticated;

create trigger "bsb_role_scope"
  before insert or update of "role_id" on "large_app"."organization_users"
  for each row
  execute function "better_supabase"."membership_role_scope"();

-- blocks.memberships.options.sameTenant: a row may reference only a row of
-- its own tenant, whoever writes it (a client policy, the service role or an
-- admin connection). Arguments: the column, the row's tenant column, the
-- referenced table, its key and tenant columns, and an optional condition on
-- the referenced row p. A null reference passes; the foreign key, if any,
-- still checks that the row exists.
create or replace function better_supabase.same_tenant()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  matched boolean;
  extra text := '';
  shared boolean := tg_nargs > 5 and tg_argv[5] = 'shared';
  where_at integer := case when shared then 6 else 5 end;
  i integer;
  tenant_test text;
begin
  if pg_catalog.to_jsonb(new) -> tg_argv[0] = 'null'::jsonb then
    return new;
  end if;
  if tg_nargs > where_at and tg_argv[where_at] <> '' then
    extra := ' and (' || tg_argv[where_at] || ')';
  end if;
  i := where_at + 1;
  while i + 1 < tg_nargs loop
    extra := extra || pg_catalog.format(' and p.%I is not distinct from ($1).%I', tg_argv[i + 1], tg_argv[i]);
    i := i + 2;
  end loop;
  if shared then
    tenant_test := pg_catalog.format('p.%I is null or p.%I is not distinct from ($1).%I', tg_argv[4], tg_argv[4], tg_argv[1]);
  else
    tenant_test := pg_catalog.format('p.%I is not distinct from ($1).%I', tg_argv[4], tg_argv[1]);
  end if;
  execute pg_catalog.format(
    'select exists (select 1 from %s p where p.%I = ($1).%I and (%s)%s)',
    tg_argv[2], tg_argv[3], tg_argv[0], tenant_test, extra
  ) into matched using new;
  if not matched then
    raise exception '%.% must reference a row of % in the same tenant', tg_table_name, tg_argv[0], tg_argv[2]
      using errcode = '23514', hint = 'TENANT_MISMATCH';
  end if;
  return new;
end;
$$;

revoke execute on function better_supabase.same_tenant() from public, anon, authenticated;

create trigger "bsb_same_tenant_project_id"
  before insert or update of "project_id", "organization_id" on "large_app"."tasks"
  for each row
  execute function
    better_supabase.same_tenant('project_id', 'organization_id', '"large_app"."projects"', 'id',
    'organization_id');

create trigger "bsb_same_tenant_customer_id"
  before insert or update of "customer_id", "organization_id" on "large_app"."customer_contacts"
  for each row
  execute function
    better_supabase.same_tenant('customer_id', 'organization_id', '"large_app"."customers"', 'id',
    'organization_id');

create trigger "bsb_same_tenant_contact_id"
  before insert or update of "contact_id", "organization_id", "customer_id" on "large_app"."tasks"
  for each row
  execute function
    better_supabase.same_tenant('contact_id', 'organization_id', '"large_app"."customer_contacts"',
    'id', 'organization_id', '', 'customer_id', 'customer_id');

create trigger "bsb_same_tenant_customer_id"
  before insert or update of "customer_id", "organization_id", "project_id" on "large_app"."tasks"
  for each row
  execute function
    better_supabase.same_tenant('customer_id', 'organization_id', '"large_app"."customers"', 'id',
    'organization_id',
    'p."id" is not distinct from (select h."customer_id" from "large_app"."projects" h where h."id" = ($1)."project_id")');

create trigger "bsb_same_tenant_label_id"
  before insert or update of "label_id", "organization_id" on "large_app"."tasks"
  for each row
  execute function
    better_supabase.same_tenant('label_id', 'organization_id', '"large_app"."organization_tags"',
    'id', 'tenant_id', 'p.kind = ''task''');

create trigger "bsb_same_tenant_team_id"
  before insert or update of "team_id", "organization_id" on "large_app"."file_node_grant"
  for each row
  execute function
    better_supabase.same_tenant('team_id', 'organization_id', '"large_app"."teams"', 'id',
    'tenant_id');

create trigger "bsb_same_tenant_department_team_id"
  before insert or update of "department_team_id", "organization_id" on "large_app"."employees"
  for each row
  execute function
    better_supabase.same_tenant('department_team_id', 'organization_id', '"large_app"."teams"',
    'id', 'tenant_id');

create trigger "bsb_same_tenant_destination_id"
  before insert or update of "destination_id", "organization_id" on "large_app"."webhook_deliveries"
  for each row
  execute function
    better_supabase.same_tenant('destination_id', 'organization_id',
    '"large_app"."webhook_destinations"', 'id', 'organization_id');

create trigger "bsb_same_tenant_event_id"
  before insert or update of "event_id", "organization_id" on "large_app"."notification_recipients"
  for each row
  execute function
    better_supabase.same_tenant('event_id', 'organization_id', '"large_app"."notification_events"',
    'id', 'organization_id');

create trigger "bsb_same_tenant_recipient_id"
  before insert or update of "recipient_id",
    "organization_id" on "large_app"."notification_deliveries"
  for each row
  execute function
    better_supabase.same_tenant('recipient_id', 'organization_id',
    '"large_app"."notification_recipients"', 'id', 'organization_id');

create trigger "bsb_same_tenant_destination_id"
  before insert or update of "destination_id",
    "organization_id" on "large_app"."webhook_destination_secrets"
  for each row
  execute function
    better_supabase.same_tenant('destination_id', 'organization_id',
    '"large_app"."webhook_destinations"', 'id', 'organization_id');

create trigger "bsb_same_tenant_event_id"
  before insert or update of "event_id", "organization_id" on "large_app"."webhook_deliveries"
  for each row
  execute function
    better_supabase.same_tenant('event_id', 'organization_id', '"large_app"."workflow_events"',
    'id', 'organization_id', 'shared');

create trigger "bsb_same_tenant_workflow_run_id"
  before insert or update of "workflow_run_id",
    "organization_id" on "large_app"."webhook_deliveries"
  for each row
  execute function
    better_supabase.same_tenant('workflow_run_id', 'organization_id', '"large_app"."workflow_runs"',
    'id', 'organization_id', 'shared');

create trigger "bsb_same_tenant_parent_id"
  before insert or update of "parent_id", "organization_id" on "large_app"."file_node"
  for each row
  execute function
    better_supabase.same_tenant('parent_id', 'organization_id', '"large_app"."file_node"', 'id',
    'organization_id');

create trigger "bsb_same_tenant_file_node_id"
  before insert or update of "file_node_id", "organization_id" on "large_app"."file_node_grant"
  for each row
  execute function
    better_supabase.same_tenant('file_node_id', 'organization_id', '"large_app"."file_node"', 'id',
    'organization_id');

create trigger "bsb_same_tenant_reports_to_employee_id"
  before insert or update of "reports_to_employee_id", "organization_id" on "large_app"."employees"
  for each row
  execute function
    better_supabase.same_tenant('reports_to_employee_id', 'organization_id',
    '"large_app"."employees"', 'id', 'organization_id');

create trigger "bsb_same_tenant_customer_id"
  before insert or update of "customer_id", "organization_id" on "large_app"."projects"
  for each row
  execute function
    better_supabase.same_tenant('customer_id', 'organization_id', '"large_app"."customers"', 'id',
    'organization_id');

-- The `tenant_id` claim, then large_app.profiles.active_organization_id, while the
-- caller is still a member.
create or replace function better_supabase.current_tenant_id()
  returns uuid
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(
    (select m."organization_id"::text from "large_app"."organization_users" m where m."organization_id"::text = nullif(coalesce(auth.jwt() ->> 'tenant_id', auth.jwt() -> 'app_metadata' ->> 'tenant_id'), '') and m."user_id" = auth.uid() limit 1),
    (select m."organization_id"::text from "large_app"."organization_users" m where m."organization_id"::text = (select p."active_organization_id"::text from "large_app"."profiles" p where p."user_id" = auth.uid()) and m."user_id" = auth.uid() limit 1)
  )::uuid
$$;

revoke execute on function better_supabase.current_tenant_id() from public;

grant execute
  on function better_supabase.current_tenant_id()
  to anon, authenticated, service_role, supabase_auth_admin;

-- Policies compare against the set once per statement:
--   using (organization_id in (select better_supabase.member_organization_ids('{owner,admin}')))
-- has_organization_role(organization) answers for one organization, in functions and checks.
-- Prefer the access contract (better_supabase.can, tenant_ids_with) for
-- permission checks; these answer by role name.
-- Under the authorization provider, membership comes from its memberIds;
-- the memberships table only names roles.
create or replace function better_supabase.member_organization_ids (
  roles text[] default null
)
  returns setof uuid
  language sql
  rows 1
  stable
  security definer
  set search_path = ''
  as $$
  select p.id
  from large_app.authz_organization_member_ids() as p(id)
  where member_organization_ids.roles is null
    and not better_supabase.user_disabled((select auth.uid()))
    and not better_supabase.tenant_disabled(p.id)
    and (
    coalesce((select auth.jwt() -> 'act' ->> 'kind'), '') is distinct from 'support'
    or (select better_supabase.support_session_live())
  ) and p.id::text = coalesce((select better_supabase.support_tenant_id()), p.id::text)
  union
  select m."organization_id"
  from "large_app"."organization_users" m
  where member_organization_ids.roles is not null
    and m."user_id" = (select auth.uid())
    and (select r."key"::text from "large_app"."roles" r where r."id"::text = (m."role_id")::text) = any (member_organization_ids.roles)
    and not better_supabase.user_disabled(m."user_id")
    and not better_supabase.tenant_disabled(m."organization_id")
    and (
    coalesce((select auth.jwt() -> 'act' ->> 'kind'), '') is distinct from 'support'
    or (select better_supabase.support_session_live())
  ) and m."organization_id"::text = coalesce((select better_supabase.support_tenant_id()), m."organization_id"::text)
    and m."organization_id" in (select p.id from large_app.authz_organization_member_ids() as p(id))
$$;

create or replace function better_supabase.has_organization_role (
  organization uuid,
  roles        text[] default null
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select has_organization_role.organization in (
    select better_supabase.member_organization_ids(has_organization_role.roles)
  )
$$;

-- The role of a user in a tenant, or null when they aren't a member.
create or replace function better_supabase.organization_member_role (
  organization uuid,
  member       uuid
)
  returns text
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select (select r."key"::text from "large_app"."roles" r where r."id"::text = (m."role_id")::text) from "large_app"."organization_users" m where m."organization_id" = organization_member_role.organization and m."user_id" = organization_member_role.member and m."organization_id" in (select p.id from large_app.authz_organization_member_ids_for(organization_member_role.member) as p(id))
$$;

-- The roles of a user in a tenant, highest-ranked first, or null when they
-- aren't a member.
create or replace function better_supabase.organization_member_roles (
  organization uuid,
  member       uuid
)
  returns text[]
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select array[(select r."key"::text from "large_app"."roles" r where r."id"::text = (m."role_id")::text)]::text[]
  from "large_app"."organization_users" m where m."organization_id" = organization_member_roles.organization and m."user_id" = organization_member_roles.member and m."organization_id" in (select p.id from large_app.authz_organization_member_ids_for(organization_member_roles.member) as p(id))
$$;

revoke execute
  on function better_supabase.organization_member_roles(uuid, uuid)
  from public, anon, authenticated;

grant execute on function better_supabase.organization_member_roles(uuid, uuid) to service_role;

create policy bsb_memberships_read on "large_app"."organization_users"
  for select
  to authenticated
  using
    ("user_id" = (select auth.uid()) or "organization_id" in (select
    better_supabase.member_organization_ids()));

revoke execute on function better_supabase.member_organization_ids(text[]) from public;

revoke execute on function better_supabase.has_organization_role(uuid, text[]) from public;

revoke execute
  on function better_supabase.organization_member_role(uuid, uuid)
  from public, anon, authenticated;

grant execute
  on function better_supabase.member_organization_ids(text[])
  to anon, authenticated, service_role;

grant execute
  on function better_supabase.has_organization_role(uuid, text[])
  to anon, authenticated, service_role;

grant execute on function better_supabase.organization_member_role(uuid, uuid) to service_role;

-- The memberships claim. `claimFormat: 'array'` (the default) is
-- [{ scope, id, roles }]; `'map'` is { [tenant id]: role }; `'summary'`
-- is { form, roles, tenants } with a role index per tenant, or a sorted
-- array of indexes when a member holds several roles. When an
-- authorization provider's hook writes this claim, use its hook instead.
-- Otherwise call it from your custom access token hook:
--   return jsonb_set(event, '{claims,memberships}',
--     better_supabase.membership_claims((event ->> 'user_id')::uuid));
-- Disabled users and tenants (blocks.permissions.disabled) are left out.
-- The claim holds the 50 oldest memberships (claimLimit), so a token
-- stays small; membership_claims_truncated says when more exist, for a
-- memberships_truncated claim that sends the app to the database instead:
--   event := jsonb_set(event, '{claims,memberships_truncated}',
--     to_jsonb(better_supabase.membership_claims_truncated((event ->> 'user_id')::uuid)));
create or replace function better_supabase.membership_claims (
  user_id uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'scope', 'tenant',
      'id', m."organization_id",
      'roles', jsonb_build_array((select r."key"::text from "large_app"."roles" r where r."id"::text = (m."role_id")::text))
    ) order by m."created_at", m."organization_id"), '[]'::jsonb)
  from (
    select m.*
    from "large_app"."organization_users" m
    where m."user_id" = membership_claims.user_id
      and not better_supabase.user_disabled(membership_claims.user_id)
      and not better_supabase.tenant_disabled(m."organization_id")
    order by m."created_at", m."organization_id"
    limit 50
  ) m
$$;

revoke execute on function better_supabase.membership_claims(uuid) from public, anon, authenticated;

grant execute
  on function better_supabase.membership_claims(uuid)
  to service_role, supabase_auth_admin;

-- Whether the user has more memberships than membership_claims holds.
create or replace function better_supabase.membership_claims_truncated (
  user_id uuid
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select count(*) > 50
  from (
    select 1
    from "large_app"."organization_users" m
    where m."user_id" = membership_claims_truncated.user_id
      and not better_supabase.user_disabled(membership_claims_truncated.user_id)
      and not better_supabase.tenant_disabled(m."organization_id")
    limit 51
  ) x
$$;

revoke execute
  on function better_supabase.membership_claims_truncated(uuid)
  from public, anon, authenticated;

grant execute
  on function better_supabase.membership_claims_truncated(uuid)
  to service_role, supabase_auth_admin;

reset check_function_bodies;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "large_app"."organization_users"
  as restrictive
  for select
  to public
  using (
    "organization_id" in (select better_supabase.member_organization_ids())
    or
      ("user_id" = (select auth.uid()) or "organization_id" in (select
      better_supabase.member_organization_ids()))
  );

create policy bsb_tenant_scope_insert on "large_app"."organization_users"
  as restrictive
  for insert
  to public
  with check ("organization_id" in (select better_supabase.member_organization_ids()));

create policy bsb_tenant_scope_update on "large_app"."organization_users"
  as restrictive
  for update
  to public
  using ("organization_id" in (select better_supabase.member_organization_ids()))
  with check ("organization_id" in (select better_supabase.member_organization_ids()));

create policy bsb_tenant_scope_delete on "large_app"."organization_users"
  as restrictive
  for delete
  to public
  using ("organization_id" in (select better_supabase.member_organization_ids()));

-- What memberships declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_memberships"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"memberships","level":1,"tables":[
  {"name":"large_app.organization_users","table":"\"large_app\".\"organization_users\"","user":"user_id","tenant":"organization_id","restore":false}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_memberships"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_memberships"() to service_role;
