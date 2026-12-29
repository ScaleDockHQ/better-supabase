-- ==== alone: schema supabase/schemas/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block row-scopes@1 managed
-- @bsb-hash sha256:c72608d8f7f88da3676a3574f1756abda883bb45cb819a65652feaa12ac6180a
-- Limits what a user sees inside a tenant by a link value (a branch, a legal entity), by ownership or through a linked record, with a restrictive policy on each scoped record type.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Row scopes: a user's assignments of a link value (a branch, a legal entity)
-- or of their own records narrow the rows they see inside a tenant, through a
-- restrictive policy on each scoped record type.
create table "better_supabase"."row_scopes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "kind" text not null constraint bsb_row_scopes_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "value_id" uuid,
  "applies_to" text[],
  "is_default" boolean not null default false constraint bsb_row_scopes_check check (not "is_default" or "value_id" is not null),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create unique index row_scopes_unique_idx on "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind", (coalesce("value_id", '00000000-0000-0000-0000-000000000000'::uuid)));
create unique index row_scopes_default_idx on "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind") where "is_default";
create index row_scopes_user_idx on "better_supabase"."row_scopes" ("user_id", "kind");
create index row_scopes_created_by_idx on "better_supabase"."row_scopes" ("created_by") where "created_by" is not null;
alter table "better_supabase"."row_scopes" enable row level security;
revoke all on "better_supabase"."row_scopes" from public, anon, authenticated;
grant select on "better_supabase"."row_scopes" to authenticated;
grant all on "better_supabase"."row_scopes" to service_role;
create policy bsb_row_scopes_read on "better_supabase"."row_scopes"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))));
-- The tenants where the caller has an assignment of the kind (any kind when it
-- is null) that applies to the record type. Policies call these in a subquery,
-- so Postgres evaluates them once per statement.
create or replace function "better_supabase"."row_scope_tenants"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select distinct x."tenant_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid() and (row_scope_tenants.subject_type is null or x."applies_to" is null or row_scope_tenants.subject_type = any(x."applies_to"))
    and (row_scope_tenants.kind is null or x."kind" = row_scope_tenants.kind)
$$;
revoke execute on function "better_supabase"."row_scope_tenants"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_tenants"(text, text) to authenticated, service_role;

-- The values the caller is assigned for the kind, across tenants: ids are
-- unique, and a policy asks for the values only in a tenant the caller is
-- restricted in.
create or replace function "better_supabase"."row_scope_values"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."kind" = row_scope_values.kind
    and x."value_id" is not null
    and (row_scope_values.subject_type is null or x."applies_to" is null or row_scope_values.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_values"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_values"(text, text) to authenticated, service_role;

-- The caller's default value of the kind in a tenant, for a new record.
create or replace function "better_supabase"."row_scope_default"(kind text, subject_type text, tenant uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."tenant_id" = row_scope_default.tenant
    and x."kind" = row_scope_default.kind
    and x."is_default"
    and (x."applies_to" is null or row_scope_default.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_default"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."row_scope_default"(text, text, uuid) to authenticated, service_role;
-- Gives a user a scope in a tenant: kind is a scope of config, value the id
-- the user is limited to (none for an owner scope), applies_to the record types
-- it limits (all of the kind's types when null). is_default makes the value the
-- user's default on new records of the kind. Assigning the same value again
-- changes applies_to and is_default. Needs row_scopes.manage.
create or replace function "better_supabase"."assign_row_scope"(tenant uuid, target_user uuid, kind text, value_id uuid default null, applies_to text[] default null, is_default boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."row_scopes";
  v_row "better_supabase"."row_scopes";
  v_types text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', assign_row_scope.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to assign a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  if assign_row_scope.kind is null or not false then
    raise exception 'kind must be a scope kind declared in blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_KIND_UNKNOWN';
  end if;
  if assign_row_scope.kind in (null) then
    if assign_row_scope.value_id is not null or assign_row_scope.is_default then
      raise exception 'An owner scope has no value and no default' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
    end if;
  elsif assign_row_scope.value_id is null then
    raise exception 'A link scope needs the value the user is limited to' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  v_types := array[]::text[];
  if assign_row_scope.applies_to is not null and (
    cardinality(assign_row_scope.applies_to) = 0
    or not assign_row_scope.applies_to <@ v_types
  ) then
    raise exception 'applies_to must list record types of blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  if not exists (select 1 from auth.users u where u.id = assign_row_scope.target_user) then
    raise exception 'No user has this id' using errcode = 'P0002', hint = 'ROW_SCOPE_USER_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."row_scopes" x
  where x."tenant_id" = assign_row_scope.tenant
    and x."user_id" = assign_row_scope.target_user
    and x."kind" = assign_row_scope.kind
    and coalesce(x."value_id", '00000000-0000-0000-0000-000000000000'::uuid) = coalesce(assign_row_scope.value_id, '00000000-0000-0000-0000-000000000000'::uuid)
  for update;
  if assign_row_scope.is_default then
    update "better_supabase"."row_scopes" x set "is_default" = false
    where x."tenant_id" = assign_row_scope.tenant
      and x."user_id" = assign_row_scope.target_user
      and x."kind" = assign_row_scope.kind
      and x."is_default"
      and x."id" is distinct from v_old."id";
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind", "value_id", "applies_to", "is_default", "created_by")
    values (assign_row_scope.tenant, assign_row_scope.target_user, assign_row_scope.kind, assign_row_scope.value_id, assign_row_scope.applies_to, assign_row_scope.is_default, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."row_scopes" x set
      "applies_to" = assign_row_scope.applies_to,
      "is_default" = assign_row_scope.is_default
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id", 'appliesTo', to_jsonb(v_row."applies_to"), 'isDefault', v_row."is_default", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) from public, anon;
grant execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) to authenticated, service_role;

-- Takes an assignment away. Needs row_scopes.manage in its tenant.
create or replace function "better_supabase"."revoke_row_scope"(scope uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."row_scopes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."row_scopes" x where x."id" = revoke_row_scope.scope;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or (v_row."user_id" = (select auth.uid()) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false))) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false)) then
    raise exception 'You need row_scopes.manage to revoke a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  delete from "better_supabase"."row_scopes" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_row_scope"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_row_scope"(uuid) to authenticated, service_role;

-- The assignments of a user in a tenant: the caller's own (target_user null),
-- or anyone's with row_scopes.manage.
create or replace function "better_supabase"."list_row_scopes"(tenant uuid, target_user uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := coalesce(list_row_scopes.target_user, auth.uid());
begin
  if v_user is distinct from auth.uid()
    and not coalesce(better_supabase.can('tenant', list_row_scopes.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to read another user''s row scopes' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'kind', x."kind", 'valueId', x."value_id", 'appliesTo', to_jsonb(x."applies_to"), 'isDefault', x."is_default", 'createdBy', x."created_by", 'createdAt', x."created_at") order by x."kind", x."created_at", x."id")
    from "better_supabase"."row_scopes" x
    where x."tenant_id" = list_row_scopes.tenant and x."user_id" = v_user
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_row_scopes"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_row_scopes"(uuid, uuid) to authenticated, service_role;

-- The declared scopes: record type, kind, relation and column.
create or replace function "better_supabase"."row_scope_kinds"()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select '[]'::jsonb
$$;
revoke execute on function "better_supabase"."row_scope_kinds"() from public, anon;
grant execute on function "better_supabase"."row_scope_kinds"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."row_scopes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."row_scopes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."row_scopes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."row_scopes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What row-scopes declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_row_scopes"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"row-scopes","level":4,"operations":{"manage":"row_scopes.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_row_scopes"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_row_scopes"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block-data row-scopes
-- @bsb-hash sha256:2b01cb05ccbf8736343b98035b139e9fbb9720af9e827804bf4379c840b2fbcf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('row-scopes', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block row-scopes@1 managed
-- @bsb-hash sha256:4b1e4b5044ca4efcbbb55b804c9b9afa55cb8404b196f3045d2a999da333ddb6
-- Limits what a user sees inside a tenant by a link value (a branch, a legal entity), by ownership or through a linked record, with a restrictive policy on each scoped record type.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Row scopes: a user's assignments of a link value (a branch, a legal entity)
-- or of their own records narrow the rows they see inside a tenant, through a
-- restrictive policy on each scoped record type.
create table "better_supabase"."row_scopes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "kind" text not null constraint bsb_row_scopes_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "value_id" uuid,
  "applies_to" text[],
  "is_default" boolean not null default false constraint bsb_row_scopes_check check (not "is_default" or "value_id" is not null),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create unique index row_scopes_unique_idx on "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind", (coalesce("value_id", '00000000-0000-0000-0000-000000000000'::uuid)));
create unique index row_scopes_default_idx on "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind") where "is_default";
create index row_scopes_user_idx on "better_supabase"."row_scopes" ("user_id", "kind");
create index row_scopes_created_by_idx on "better_supabase"."row_scopes" ("created_by") where "created_by" is not null;
alter table "better_supabase"."row_scopes" enable row level security;
revoke all on "better_supabase"."row_scopes" from public, anon, authenticated;
grant select on "better_supabase"."row_scopes" to authenticated;
grant all on "better_supabase"."row_scopes" to service_role;
create policy bsb_row_scopes_read on "better_supabase"."row_scopes"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))));
-- The tenants where the caller has an assignment of the kind (any kind when it
-- is null) that applies to the record type. Policies call these in a subquery,
-- so Postgres evaluates them once per statement.
create or replace function "better_supabase"."row_scope_tenants"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select distinct x."tenant_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid() and (row_scope_tenants.subject_type is null or x."applies_to" is null or row_scope_tenants.subject_type = any(x."applies_to"))
    and (row_scope_tenants.kind is null or x."kind" = row_scope_tenants.kind)
$$;
revoke execute on function "better_supabase"."row_scope_tenants"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_tenants"(text, text) to authenticated, service_role;

-- The values the caller is assigned for the kind, across tenants: ids are
-- unique, and a policy asks for the values only in a tenant the caller is
-- restricted in.
create or replace function "better_supabase"."row_scope_values"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."kind" = row_scope_values.kind
    and x."value_id" is not null
    and (row_scope_values.subject_type is null or x."applies_to" is null or row_scope_values.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_values"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_values"(text, text) to authenticated, service_role;

-- The caller's default value of the kind in a tenant, for a new record.
create or replace function "better_supabase"."row_scope_default"(kind text, subject_type text, tenant uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."tenant_id" = row_scope_default.tenant
    and x."kind" = row_scope_default.kind
    and x."is_default"
    and (x."applies_to" is null or row_scope_default.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_default"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."row_scope_default"(text, text, uuid) to authenticated, service_role;
-- Gives a user a scope in a tenant: kind is a scope of config, value the id
-- the user is limited to (none for an owner scope), applies_to the record types
-- it limits (all of the kind's types when null). is_default makes the value the
-- user's default on new records of the kind. Assigning the same value again
-- changes applies_to and is_default. Needs row_scopes.manage.
create or replace function "better_supabase"."assign_row_scope"(tenant uuid, target_user uuid, kind text, value_id uuid default null, applies_to text[] default null, is_default boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."row_scopes";
  v_row "better_supabase"."row_scopes";
  v_types text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', assign_row_scope.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to assign a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  if assign_row_scope.kind is null or not false then
    raise exception 'kind must be a scope kind declared in blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_KIND_UNKNOWN';
  end if;
  if assign_row_scope.kind in (null) then
    if assign_row_scope.value_id is not null or assign_row_scope.is_default then
      raise exception 'An owner scope has no value and no default' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
    end if;
  elsif assign_row_scope.value_id is null then
    raise exception 'A link scope needs the value the user is limited to' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  v_types := array[]::text[];
  if assign_row_scope.applies_to is not null and (
    cardinality(assign_row_scope.applies_to) = 0
    or not assign_row_scope.applies_to <@ v_types
  ) then
    raise exception 'applies_to must list record types of blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  if not exists (select 1 from auth.users u where u.id = assign_row_scope.target_user) then
    raise exception 'No user has this id' using errcode = 'P0002', hint = 'ROW_SCOPE_USER_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."row_scopes" x
  where x."tenant_id" = assign_row_scope.tenant
    and x."user_id" = assign_row_scope.target_user
    and x."kind" = assign_row_scope.kind
    and coalesce(x."value_id", '00000000-0000-0000-0000-000000000000'::uuid) = coalesce(assign_row_scope.value_id, '00000000-0000-0000-0000-000000000000'::uuid)
  for update;
  if assign_row_scope.is_default then
    update "better_supabase"."row_scopes" x set "is_default" = false
    where x."tenant_id" = assign_row_scope.tenant
      and x."user_id" = assign_row_scope.target_user
      and x."kind" = assign_row_scope.kind
      and x."is_default"
      and x."id" is distinct from v_old."id";
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind", "value_id", "applies_to", "is_default", "created_by")
    values (assign_row_scope.tenant, assign_row_scope.target_user, assign_row_scope.kind, assign_row_scope.value_id, assign_row_scope.applies_to, assign_row_scope.is_default, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."row_scopes" x set
      "applies_to" = assign_row_scope.applies_to,
      "is_default" = assign_row_scope.is_default
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    perform "better_supabase".emit_event('row_scope.created', jsonb_build_object('organizationId', v_row."tenant_id", 'rowScopeId', v_row."id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id"), 'row-scopes/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/row-scopes');
  perform better_supabase.audit_event(
    event_type => 'row_scope.created',
    category => 'access',
    target_type => 'row_scope',
    record_id => v_row."id"::text,
    target_label => v_row."kind",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'rowScopeId', v_row."id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id")
  );
  else
    perform "better_supabase".emit_event('row_scope.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'rowScopeId', v_row."id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id"), 'row-scopes/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/row-scopes');
  perform better_supabase.audit_event(
    event_type => 'row_scope.updated',
    category => 'access',
    target_type => 'row_scope',
    record_id => v_row."id"::text,
    target_label => v_row."kind",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'rowScopeId', v_row."id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id", 'appliesTo', to_jsonb(v_row."applies_to"), 'isDefault', v_row."is_default", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) from public, anon;
grant execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) to authenticated, service_role;

-- Takes an assignment away. Needs row_scopes.manage in its tenant.
create or replace function "better_supabase"."revoke_row_scope"(scope uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."row_scopes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."row_scopes" x where x."id" = revoke_row_scope.scope;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or (v_row."user_id" = (select auth.uid()) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false))) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false)) then
    raise exception 'You need row_scopes.manage to revoke a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  delete from "better_supabase"."row_scopes" x where x."id" = v_row."id";
  perform "better_supabase".emit_event('row_scope.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'rowScopeId', v_row."id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id"), 'row-scopes/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/row-scopes');
  perform better_supabase.audit_event(
    event_type => 'row_scope.deleted',
    category => 'access',
    target_type => 'row_scope',
    record_id => v_row."id"::text,
    target_label => v_row."kind",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'rowScopeId', v_row."id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id")
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_row_scope"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_row_scope"(uuid) to authenticated, service_role;

-- The assignments of a user in a tenant: the caller's own (target_user null),
-- or anyone's with row_scopes.manage.
create or replace function "better_supabase"."list_row_scopes"(tenant uuid, target_user uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := coalesce(list_row_scopes.target_user, auth.uid());
begin
  if v_user is distinct from auth.uid()
    and not coalesce(better_supabase.can('tenant', list_row_scopes.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to read another user''s row scopes' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'kind', x."kind", 'valueId', x."value_id", 'appliesTo', to_jsonb(x."applies_to"), 'isDefault', x."is_default", 'createdBy', x."created_by", 'createdAt', x."created_at") order by x."kind", x."created_at", x."id")
    from "better_supabase"."row_scopes" x
    where x."tenant_id" = list_row_scopes.tenant and x."user_id" = v_user
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_row_scopes"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_row_scopes"(uuid, uuid) to authenticated, service_role;

-- The declared scopes: record type, kind, relation and column.
create or replace function "better_supabase"."row_scope_kinds"()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select '[]'::jsonb
$$;
revoke execute on function "better_supabase"."row_scope_kinds"() from public, anon;
grant execute on function "better_supabase"."row_scope_kinds"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."row_scopes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."row_scopes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."row_scopes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."row_scopes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What row-scopes declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_row_scopes"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"row-scopes","level":4,"operations":{"manage":"row_scopes.manage"},"tables":[
  {"name":"better_supabase.row_scopes","table":"\"better_supabase\".\"row_scopes\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_row_scopes"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_row_scopes"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.row_scopes deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"row_scope","event_prefix":"row_scope"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block-data row-scopes
-- @bsb-hash sha256:2b01cb05ccbf8736343b98035b139e9fbb9720af9e827804bf4379c840b2fbcf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('row-scopes', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block row-scopes@1 managed
-- @bsb-hash sha256:d78b37c30627679ed345eeb096bd75dc11f785215b9bd4c7cc3b0a965ac08ff9
-- Limits what a user sees inside a tenant by a link value (a branch, a legal entity), by ownership or through a linked record, with a restrictive policy on each scoped record type.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Row scopes: a user's assignments of a link value (a branch, a legal entity)
-- or of their own records narrow the rows they see inside a tenant, through a
-- restrictive policy on each scoped record type.
create table "app_private"."row_scopes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "kind" text not null constraint bsb_row_scopes_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "value_id" uuid,
  "applies_to" text[],
  "is_default" boolean not null default false constraint bsb_row_scopes_check check (not "is_default" or "value_id" is not null),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create unique index row_scopes_unique_idx on "app_private"."row_scopes" ("tenant_id", "user_id", "kind", (coalesce("value_id", '00000000-0000-0000-0000-000000000000'::uuid)));
create unique index row_scopes_default_idx on "app_private"."row_scopes" ("tenant_id", "user_id", "kind") where "is_default";
create index row_scopes_user_idx on "app_private"."row_scopes" ("user_id", "kind");
create index row_scopes_created_by_idx on "app_private"."row_scopes" ("created_by") where "created_by" is not null;
alter table "app_private"."row_scopes" enable row level security;
revoke all on "app_private"."row_scopes" from public, anon, authenticated;
grant select on "app_private"."row_scopes" to authenticated;
grant all on "app_private"."row_scopes" to service_role;
create policy bsb_row_scopes_read on "app_private"."row_scopes"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))));
-- The tenants where the caller has an assignment of the kind (any kind when it
-- is null) that applies to the record type. Policies call these in a subquery,
-- so Postgres evaluates them once per statement.
create or replace function "app_private"."row_scope_tenants"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select distinct x."tenant_id" from "app_private"."row_scopes" x
  where x."user_id" = auth.uid() and (row_scope_tenants.subject_type is null or x."applies_to" is null or row_scope_tenants.subject_type = any(x."applies_to"))
    and (row_scope_tenants.kind is null or x."kind" = row_scope_tenants.kind)
$$;
revoke execute on function "app_private"."row_scope_tenants"(text, text) from public, anon;
grant execute on function "app_private"."row_scope_tenants"(text, text) to authenticated, service_role;

-- The values the caller is assigned for the kind, across tenants: ids are
-- unique, and a policy asks for the values only in a tenant the caller is
-- restricted in.
create or replace function "app_private"."row_scope_values"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "app_private"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."kind" = row_scope_values.kind
    and x."value_id" is not null
    and (row_scope_values.subject_type is null or x."applies_to" is null or row_scope_values.subject_type = any(x."applies_to"))
$$;
revoke execute on function "app_private"."row_scope_values"(text, text) from public, anon;
grant execute on function "app_private"."row_scope_values"(text, text) to authenticated, service_role;

-- The caller's default value of the kind in a tenant, for a new record.
create or replace function "app_private"."row_scope_default"(kind text, subject_type text, tenant uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "app_private"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."tenant_id" = row_scope_default.tenant
    and x."kind" = row_scope_default.kind
    and x."is_default"
    and (x."applies_to" is null or row_scope_default.subject_type = any(x."applies_to"))
$$;
revoke execute on function "app_private"."row_scope_default"(text, text, uuid) from public, anon;
grant execute on function "app_private"."row_scope_default"(text, text, uuid) to authenticated, service_role;
-- Gives a user a scope in a tenant: kind is a scope of config, value the id
-- the user is limited to (none for an owner scope), applies_to the record types
-- it limits (all of the kind's types when null). is_default makes the value the
-- user's default on new records of the kind. Assigning the same value again
-- changes applies_to and is_default. Needs row_scopes.manage.
create or replace function "app_private"."assign_row_scope"(tenant uuid, target_user uuid, kind text, value_id uuid default null, applies_to text[] default null, is_default boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "app_private"."row_scopes";
  v_row "app_private"."row_scopes";
  v_types text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', assign_row_scope.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to assign a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  if assign_row_scope.kind is null or not false then
    raise exception 'kind must be a scope kind declared in blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_KIND_UNKNOWN';
  end if;
  if assign_row_scope.kind in (null) then
    if assign_row_scope.value_id is not null or assign_row_scope.is_default then
      raise exception 'An owner scope has no value and no default' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
    end if;
  elsif assign_row_scope.value_id is null then
    raise exception 'A link scope needs the value the user is limited to' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  v_types := array[]::text[];
  if assign_row_scope.applies_to is not null and (
    cardinality(assign_row_scope.applies_to) = 0
    or not assign_row_scope.applies_to <@ v_types
  ) then
    raise exception 'applies_to must list record types of blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  if not exists (select 1 from auth.users u where u.id = assign_row_scope.target_user) then
    raise exception 'No user has this id' using errcode = 'P0002', hint = 'ROW_SCOPE_USER_NOT_FOUND';
  end if;
  select * into v_old from "app_private"."row_scopes" x
  where x."tenant_id" = assign_row_scope.tenant
    and x."user_id" = assign_row_scope.target_user
    and x."kind" = assign_row_scope.kind
    and coalesce(x."value_id", '00000000-0000-0000-0000-000000000000'::uuid) = coalesce(assign_row_scope.value_id, '00000000-0000-0000-0000-000000000000'::uuid)
  for update;
  if assign_row_scope.is_default then
    update "app_private"."row_scopes" x set "is_default" = false
    where x."tenant_id" = assign_row_scope.tenant
      and x."user_id" = assign_row_scope.target_user
      and x."kind" = assign_row_scope.kind
      and x."is_default"
      and x."id" is distinct from v_old."id";
  end if;
  if v_old."id" is null then
    insert into "app_private"."row_scopes" ("tenant_id", "user_id", "kind", "value_id", "applies_to", "is_default", "created_by")
    values (assign_row_scope.tenant, assign_row_scope.target_user, assign_row_scope.kind, assign_row_scope.value_id, assign_row_scope.applies_to, assign_row_scope.is_default, auth.uid())
    returning * into v_row;
  else
    update "app_private"."row_scopes" x set
      "applies_to" = assign_row_scope.applies_to,
      "is_default" = assign_row_scope.is_default
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id", 'appliesTo', to_jsonb(v_row."applies_to"), 'isDefault', v_row."is_default", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) from public, anon;
grant execute on function "app_private"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) to authenticated, service_role;

-- Takes an assignment away. Needs row_scopes.manage in its tenant.
create or replace function "app_private"."revoke_row_scope"(scope uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."row_scopes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."row_scopes" x where x."id" = revoke_row_scope.scope;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or (v_row."user_id" = (select auth.uid()) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false))) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false)) then
    raise exception 'You need row_scopes.manage to revoke a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  delete from "app_private"."row_scopes" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."revoke_row_scope"(uuid) from public, anon;
grant execute on function "app_private"."revoke_row_scope"(uuid) to authenticated, service_role;

-- The assignments of a user in a tenant: the caller's own (target_user null),
-- or anyone's with row_scopes.manage.
create or replace function "app_private"."list_row_scopes"(tenant uuid, target_user uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := coalesce(list_row_scopes.target_user, auth.uid());
begin
  if v_user is distinct from auth.uid()
    and not coalesce(better_supabase.can('tenant', list_row_scopes.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to read another user''s row scopes' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'kind', x."kind", 'valueId', x."value_id", 'appliesTo', to_jsonb(x."applies_to"), 'isDefault', x."is_default", 'createdBy', x."created_by", 'createdAt', x."created_at") order by x."kind", x."created_at", x."id")
    from "app_private"."row_scopes" x
    where x."tenant_id" = list_row_scopes.tenant and x."user_id" = v_user
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_row_scopes"(uuid, uuid) from public, anon;
grant execute on function "app_private"."list_row_scopes"(uuid, uuid) to authenticated, service_role;

-- The declared scopes: record type, kind, relation and column.
create or replace function "app_private"."row_scope_kinds"()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select '[]'::jsonb
$$;
revoke execute on function "app_private"."row_scope_kinds"() from public, anon;
grant execute on function "app_private"."row_scope_kinds"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."row_scopes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."row_scopes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."row_scopes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."row_scopes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What row-scopes declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_row_scopes"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"row-scopes","level":4,"operations":{"manage":"row_scopes.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_row_scopes"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_row_scopes"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block-data row-scopes
-- @bsb-hash sha256:2b01cb05ccbf8736343b98035b139e9fbb9720af9e827804bf4379c840b2fbcf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('row-scopes', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block row-scopes@1 managed
-- @bsb-hash sha256:793659424e53ce2479f691ebec6dd91f7485d37d7336671d7c559e7045a331f9
-- Limits what a user sees inside a tenant by a link value (a branch, a legal entity), by ownership or through a linked record, with a restrictive policy on each scoped record type.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Row scopes: a user's assignments of a link value (a branch, a legal entity)
-- or of their own records narrow the rows they see inside a tenant, through a
-- restrictive policy on each scoped record type.
create table "better_supabase"."row_scopes" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "kind" text not null constraint bsb_row_scopes_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "value_id" uuid,
  "applies_to" text[],
  "is_default" boolean not null default false constraint bsb_row_scopes_check check (not "is_default" or "value_id" is not null),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create unique index row_scopes_unique_idx on "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind", (coalesce("value_id", '00000000-0000-0000-0000-000000000000'::uuid)));
create unique index row_scopes_default_idx on "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind") where "is_default";
create index row_scopes_user_idx on "better_supabase"."row_scopes" ("user_id", "kind");
create index row_scopes_created_by_idx on "better_supabase"."row_scopes" ("created_by") where "created_by" is not null;
alter table "better_supabase"."row_scopes" enable row level security;
revoke all on "better_supabase"."row_scopes" from public, anon, authenticated;
grant select on "better_supabase"."row_scopes" to authenticated;
grant all on "better_supabase"."row_scopes" to service_role;
create policy bsb_row_scopes_read on "better_supabase"."row_scopes"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))));
-- The tenants where the caller has an assignment of the kind (any kind when it
-- is null) that applies to the record type. Policies call these in a subquery,
-- so Postgres evaluates them once per statement.
create or replace function "better_supabase"."row_scope_tenants"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select distinct x."tenant_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid() and (row_scope_tenants.subject_type is null or x."applies_to" is null or row_scope_tenants.subject_type = any(x."applies_to"))
    and (row_scope_tenants.kind is null or x."kind" = row_scope_tenants.kind)
$$;
revoke execute on function "better_supabase"."row_scope_tenants"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_tenants"(text, text) to authenticated, service_role;

-- The values the caller is assigned for the kind, across tenants: ids are
-- unique, and a policy asks for the values only in a tenant the caller is
-- restricted in.
create or replace function "better_supabase"."row_scope_values"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."kind" = row_scope_values.kind
    and x."value_id" is not null
    and (row_scope_values.subject_type is null or x."applies_to" is null or row_scope_values.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_values"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_values"(text, text) to authenticated, service_role;

-- The caller's default value of the kind in a tenant, for a new record.
create or replace function "better_supabase"."row_scope_default"(kind text, subject_type text, tenant uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."tenant_id" = row_scope_default.tenant
    and x."kind" = row_scope_default.kind
    and x."is_default"
    and (x."applies_to" is null or row_scope_default.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_default"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."row_scope_default"(text, text, uuid) to authenticated, service_role;
-- Gives a user a scope in a tenant: kind is a scope of config, value the id
-- the user is limited to (none for an owner scope), applies_to the record types
-- it limits (all of the kind's types when null). is_default makes the value the
-- user's default on new records of the kind. Assigning the same value again
-- changes applies_to and is_default. Needs row_scopes.manage.
create or replace function "better_supabase"."assign_row_scope"(tenant uuid, target_user uuid, kind text, value_id uuid default null, applies_to text[] default null, is_default boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."row_scopes";
  v_row "better_supabase"."row_scopes";
  v_types text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', assign_row_scope.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to assign a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  if assign_row_scope.kind is null or not false then
    raise exception 'kind must be a scope kind declared in blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_KIND_UNKNOWN';
  end if;
  if assign_row_scope.kind in (null) then
    if assign_row_scope.value_id is not null or assign_row_scope.is_default then
      raise exception 'An owner scope has no value and no default' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
    end if;
  elsif assign_row_scope.value_id is null then
    raise exception 'A link scope needs the value the user is limited to' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  v_types := array[]::text[];
  if assign_row_scope.applies_to is not null and (
    cardinality(assign_row_scope.applies_to) = 0
    or not assign_row_scope.applies_to <@ v_types
  ) then
    raise exception 'applies_to must list record types of blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  if not exists (select 1 from auth.users u where u.id = assign_row_scope.target_user) then
    raise exception 'No user has this id' using errcode = 'P0002', hint = 'ROW_SCOPE_USER_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."row_scopes" x
  where x."tenant_id" = assign_row_scope.tenant
    and x."user_id" = assign_row_scope.target_user
    and x."kind" = assign_row_scope.kind
    and coalesce(x."value_id", '00000000-0000-0000-0000-000000000000'::uuid) = coalesce(assign_row_scope.value_id, '00000000-0000-0000-0000-000000000000'::uuid)
  for update;
  if assign_row_scope.is_default then
    update "better_supabase"."row_scopes" x set "is_default" = false
    where x."tenant_id" = assign_row_scope.tenant
      and x."user_id" = assign_row_scope.target_user
      and x."kind" = assign_row_scope.kind
      and x."is_default"
      and x."id" is distinct from v_old."id";
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind", "value_id", "applies_to", "is_default", "created_by")
    values (assign_row_scope.tenant, assign_row_scope.target_user, assign_row_scope.kind, assign_row_scope.value_id, assign_row_scope.applies_to, assign_row_scope.is_default, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."row_scopes" x set
      "applies_to" = assign_row_scope.applies_to,
      "is_default" = assign_row_scope.is_default
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id", 'appliesTo', to_jsonb(v_row."applies_to"), 'isDefault', v_row."is_default", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) from public, anon;
grant execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) to authenticated, service_role;

-- Takes an assignment away. Needs row_scopes.manage in its tenant.
create or replace function "better_supabase"."revoke_row_scope"(scope uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."row_scopes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."row_scopes" x where x."id" = revoke_row_scope.scope;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or (v_row."user_id" = (select auth.uid()) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false))) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false)) then
    raise exception 'You need row_scopes.manage to revoke a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  delete from "better_supabase"."row_scopes" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_row_scope"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_row_scope"(uuid) to authenticated, service_role;

-- The assignments of a user in a tenant: the caller's own (target_user null),
-- or anyone's with row_scopes.manage.
create or replace function "better_supabase"."list_row_scopes"(tenant uuid, target_user uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := coalesce(list_row_scopes.target_user, auth.uid());
begin
  if v_user is distinct from auth.uid()
    and not coalesce(better_supabase.can('tenant', list_row_scopes.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to read another user''s row scopes' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'kind', x."kind", 'valueId', x."value_id", 'appliesTo', to_jsonb(x."applies_to"), 'isDefault', x."is_default", 'createdBy', x."created_by", 'createdAt', x."created_at") order by x."kind", x."created_at", x."id")
    from "better_supabase"."row_scopes" x
    where x."tenant_id" = list_row_scopes.tenant and x."user_id" = v_user
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_row_scopes"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_row_scopes"(uuid, uuid) to authenticated, service_role;

-- The declared scopes: record type, kind, relation and column.
create or replace function "better_supabase"."row_scope_kinds"()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select '[]'::jsonb
$$;
revoke execute on function "better_supabase"."row_scope_kinds"() from public, anon;
grant execute on function "better_supabase"."row_scope_kinds"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."row_scopes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."row_scopes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."row_scopes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."row_scopes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What row-scopes declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_row_scopes"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"row-scopes","level":4,"operations":{"manage":"row_scopes.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_row_scopes"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_row_scopes"() to service_role;

-- blocks.row-scopes.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."assign_row_scope"(tenant uuid, target_user uuid, kind text, value_id uuid default null, applies_to text[] default null, is_default boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."assign_row_scope"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) from public, anon;
grant execute on function "api"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) to authenticated, service_role;

create or replace function "api"."revoke_row_scope"(scope uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."revoke_row_scope"($1) $$;
revoke execute on function "api"."revoke_row_scope"(uuid) from public, anon;
grant execute on function "api"."revoke_row_scope"(uuid) to authenticated, service_role;

create or replace function "api"."list_row_scopes"(tenant uuid, target_user uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_row_scopes"($1, $2) $$;
revoke execute on function "api"."list_row_scopes"(uuid, uuid) from public, anon;
grant execute on function "api"."list_row_scopes"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."row_scope_kinds"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."row_scope_kinds"() $$;
revoke execute on function "api"."row_scope_kinds"() from public, anon;
grant execute on function "api"."row_scope_kinds"() to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block-data row-scopes
-- @bsb-hash sha256:2b01cb05ccbf8736343b98035b139e9fbb9720af9e827804bf4379c840b2fbcf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('row-scopes', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block row-scopes@1 managed
-- @bsb-hash sha256:e43d7b0ebed7ac3df462542abd691769756c420a89e155691fbd3077f017ddba
-- Limits what a user sees inside a tenant by a link value (a branch, a legal entity), by ownership or through a linked record, with a restrictive policy on each scoped record type.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Row scopes: a user's assignments of a link value (a branch, a legal entity)
-- or of their own records narrow the rows they see inside a tenant, through a
-- restrictive policy on each scoped record type.
-- better_supabase.row_scopes is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."row_scopes" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."row_scopes" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."row_scopes" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."row_scopes" add column if not exists "kind" text constraint bsb_row_scopes_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."row_scopes" add column if not exists "value_id" uuid;
alter table "better_supabase"."row_scopes" add column if not exists "applies_to" text[];
alter table "better_supabase"."row_scopes" add column if not exists "is_default" boolean not null default false constraint bsb_row_scopes_check check (not "is_default" or "value_id" is not null);
alter table "better_supabase"."row_scopes" add column if not exists "created_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."row_scopes" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "row_scopes_id_idx" on "better_supabase"."row_scopes" ("id");
create unique index if not exists row_scopes_unique_idx on "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind", (coalesce("value_id", '00000000-0000-0000-0000-000000000000'::uuid)));
create unique index if not exists row_scopes_default_idx on "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind") where "is_default";
create index if not exists row_scopes_user_idx on "better_supabase"."row_scopes" ("user_id", "kind");
create index if not exists row_scopes_created_by_idx on "better_supabase"."row_scopes" ("created_by") where "created_by" is not null;
alter table "better_supabase"."row_scopes" enable row level security;
grant select on "better_supabase"."row_scopes" to authenticated;
grant all on "better_supabase"."row_scopes" to service_role;
create policy bsb_row_scopes_select on "better_supabase"."row_scopes"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))));
-- The tenants where the caller has an assignment of the kind (any kind when it
-- is null) that applies to the record type. Policies call these in a subquery,
-- so Postgres evaluates them once per statement.
create or replace function "better_supabase"."row_scope_tenants"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select distinct x."tenant_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid() and (row_scope_tenants.subject_type is null or x."applies_to" is null or row_scope_tenants.subject_type = any(x."applies_to"))
    and (row_scope_tenants.kind is null or x."kind" = row_scope_tenants.kind)
$$;
revoke execute on function "better_supabase"."row_scope_tenants"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_tenants"(text, text) to authenticated, service_role;

-- The values the caller is assigned for the kind, across tenants: ids are
-- unique, and a policy asks for the values only in a tenant the caller is
-- restricted in.
create or replace function "better_supabase"."row_scope_values"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."kind" = row_scope_values.kind
    and x."value_id" is not null
    and (row_scope_values.subject_type is null or x."applies_to" is null or row_scope_values.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_values"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_values"(text, text) to authenticated, service_role;

-- The caller's default value of the kind in a tenant, for a new record.
create or replace function "better_supabase"."row_scope_default"(kind text, subject_type text, tenant uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."tenant_id" = row_scope_default.tenant
    and x."kind" = row_scope_default.kind
    and x."is_default"
    and (x."applies_to" is null or row_scope_default.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_default"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."row_scope_default"(text, text, uuid) to authenticated, service_role;
-- Gives a user a scope in a tenant: kind is a scope of config, value the id
-- the user is limited to (none for an owner scope), applies_to the record types
-- it limits (all of the kind's types when null). is_default makes the value the
-- user's default on new records of the kind. Assigning the same value again
-- changes applies_to and is_default. Needs row_scopes.manage.
create or replace function "better_supabase"."assign_row_scope"(tenant uuid, target_user uuid, kind text, value_id uuid default null, applies_to text[] default null, is_default boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."row_scopes";
  v_row "better_supabase"."row_scopes";
  v_types text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', assign_row_scope.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to assign a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  if assign_row_scope.kind is null or not false then
    raise exception 'kind must be a scope kind declared in blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_KIND_UNKNOWN';
  end if;
  if assign_row_scope.kind in (null) then
    if assign_row_scope.value_id is not null or assign_row_scope.is_default then
      raise exception 'An owner scope has no value and no default' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
    end if;
  elsif assign_row_scope.value_id is null then
    raise exception 'A link scope needs the value the user is limited to' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  v_types := array[]::text[];
  if assign_row_scope.applies_to is not null and (
    cardinality(assign_row_scope.applies_to) = 0
    or not assign_row_scope.applies_to <@ v_types
  ) then
    raise exception 'applies_to must list record types of blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  if not exists (select 1 from auth.users u where u.id = assign_row_scope.target_user) then
    raise exception 'No user has this id' using errcode = 'P0002', hint = 'ROW_SCOPE_USER_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."row_scopes" x
  where x."tenant_id" = assign_row_scope.tenant
    and x."user_id" = assign_row_scope.target_user
    and x."kind" = assign_row_scope.kind
    and coalesce(x."value_id", '00000000-0000-0000-0000-000000000000'::uuid) = coalesce(assign_row_scope.value_id, '00000000-0000-0000-0000-000000000000'::uuid)
  for update;
  if assign_row_scope.is_default then
    update "better_supabase"."row_scopes" x set "is_default" = false
    where x."tenant_id" = assign_row_scope.tenant
      and x."user_id" = assign_row_scope.target_user
      and x."kind" = assign_row_scope.kind
      and x."is_default"
      and x."id" is distinct from v_old."id";
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."row_scopes" ("tenant_id", "user_id", "kind", "value_id", "applies_to", "is_default", "created_by")
    values (assign_row_scope.tenant, assign_row_scope.target_user, assign_row_scope.kind, assign_row_scope.value_id, assign_row_scope.applies_to, assign_row_scope.is_default, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."row_scopes" x set
      "applies_to" = assign_row_scope.applies_to,
      "is_default" = assign_row_scope.is_default
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id", 'appliesTo', to_jsonb(v_row."applies_to"), 'isDefault', v_row."is_default", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) from public, anon;
grant execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) to authenticated, service_role;

-- Takes an assignment away. Needs row_scopes.manage in its tenant.
create or replace function "better_supabase"."revoke_row_scope"(scope uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."row_scopes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."row_scopes" x where x."id" = revoke_row_scope.scope;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or (v_row."user_id" = (select auth.uid()) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false))) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'row_scopes.manage'), false)) then
    raise exception 'You need row_scopes.manage to revoke a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  delete from "better_supabase"."row_scopes" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_row_scope"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_row_scope"(uuid) to authenticated, service_role;

-- The assignments of a user in a tenant: the caller's own (target_user null),
-- or anyone's with row_scopes.manage.
create or replace function "better_supabase"."list_row_scopes"(tenant uuid, target_user uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := coalesce(list_row_scopes.target_user, auth.uid());
begin
  if v_user is distinct from auth.uid()
    and not coalesce(better_supabase.can('tenant', list_row_scopes.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to read another user''s row scopes' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'kind', x."kind", 'valueId', x."value_id", 'appliesTo', to_jsonb(x."applies_to"), 'isDefault', x."is_default", 'createdBy', x."created_by", 'createdAt', x."created_at") order by x."kind", x."created_at", x."id")
    from "better_supabase"."row_scopes" x
    where x."tenant_id" = list_row_scopes.tenant and x."user_id" = v_user
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_row_scopes"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_row_scopes"(uuid, uuid) to authenticated, service_role;

-- The declared scopes: record type, kind, relation and column.
create or replace function "better_supabase"."row_scope_kinds"()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select '[]'::jsonb
$$;
revoke execute on function "better_supabase"."row_scope_kinds"() from public, anon;
grant execute on function "better_supabase"."row_scope_kinds"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."row_scopes" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."row_scopes" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."row_scopes" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."row_scopes" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- What row-scopes declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_row_scopes"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"row-scopes","level":4,"operations":{"manage":"row_scopes.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_row_scopes"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_row_scopes"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block-data row-scopes
-- @bsb-hash sha256:2b01cb05ccbf8736343b98035b139e9fbb9720af9e827804bf4379c840b2fbcf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('row-scopes', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block row-scopes@1 managed
-- @bsb-hash sha256:0f881e0c4336df99f28d31d1d61f3be263f75a8b5782463e1a7cbf95f235ca4c
-- Limits what a user sees inside a tenant by a link value (a branch, a legal entity), by ownership or through a linked record, with a restrictive policy on each scoped record type.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Row scopes: a user's assignments of a link value (a branch, a legal entity)
-- or of their own records narrow the rows they see inside a tenant, through a
-- restrictive policy on each scoped record type.
create table "better_supabase"."row_scopes" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "kind" text not null constraint bsb_row_scopes_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "value_id" uuid,
  "applies_to" text[],
  "is_default" boolean not null default false constraint bsb_row_scopes_check check (not "is_default" or "value_id" is not null),
  "created_by" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now()
);
create unique index row_scopes_unique_idx on "better_supabase"."row_scopes" ("org_id", "user_id", "kind", (coalesce("value_id", '00000000-0000-0000-0000-000000000000'::uuid)));
create unique index row_scopes_default_idx on "better_supabase"."row_scopes" ("org_id", "user_id", "kind") where "is_default";
create index row_scopes_user_idx on "better_supabase"."row_scopes" ("user_id", "kind");
create index row_scopes_created_by_idx on "better_supabase"."row_scopes" ("created_by") where "created_by" is not null;
alter table "better_supabase"."row_scopes" enable row level security;
revoke all on "better_supabase"."row_scopes" from public, anon, authenticated;
grant select on "better_supabase"."row_scopes" to authenticated;
grant all on "better_supabase"."row_scopes" to service_role;
create policy bsb_row_scopes_read on "better_supabase"."row_scopes"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))));
-- The tenants where the caller has an assignment of the kind (any kind when it
-- is null) that applies to the record type. Policies call these in a subquery,
-- so Postgres evaluates them once per statement.
create or replace function "better_supabase"."row_scope_tenants"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select distinct x."org_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid() and (row_scope_tenants.subject_type is null or x."applies_to" is null or row_scope_tenants.subject_type = any(x."applies_to"))
    and (row_scope_tenants.kind is null or x."kind" = row_scope_tenants.kind)
$$;
revoke execute on function "better_supabase"."row_scope_tenants"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_tenants"(text, text) to authenticated, service_role;

-- The values the caller is assigned for the kind, across tenants: ids are
-- unique, and a policy asks for the values only in a tenant the caller is
-- restricted in.
create or replace function "better_supabase"."row_scope_values"(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."kind" = row_scope_values.kind
    and x."value_id" is not null
    and (row_scope_values.subject_type is null or x."applies_to" is null or row_scope_values.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_values"(text, text) from public, anon;
grant execute on function "better_supabase"."row_scope_values"(text, text) to authenticated, service_role;

-- The caller's default value of the kind in a tenant, for a new record.
create or replace function "better_supabase"."row_scope_default"(kind text, subject_type text, tenant uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x."value_id" from "better_supabase"."row_scopes" x
  where x."user_id" = auth.uid()
    and x."org_id" = row_scope_default.tenant
    and x."kind" = row_scope_default.kind
    and x."is_default"
    and (x."applies_to" is null or row_scope_default.subject_type = any(x."applies_to"))
$$;
revoke execute on function "better_supabase"."row_scope_default"(text, text, uuid) from public, anon;
grant execute on function "better_supabase"."row_scope_default"(text, text, uuid) to authenticated, service_role;
-- Gives a user a scope in a tenant: kind is a scope of config, value the id
-- the user is limited to (none for an owner scope), applies_to the record types
-- it limits (all of the kind's types when null). is_default makes the value the
-- user's default on new records of the kind. Assigning the same value again
-- changes applies_to and is_default. Needs row_scopes.manage.
create or replace function "better_supabase"."assign_row_scope"(tenant uuid, target_user uuid, kind text, value_id uuid default null, applies_to text[] default null, is_default boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old "better_supabase"."row_scopes";
  v_row "better_supabase"."row_scopes";
  v_types text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not coalesce(better_supabase.can('tenant', assign_row_scope.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to assign a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  if assign_row_scope.kind is null or not false then
    raise exception 'kind must be a scope kind declared in blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_KIND_UNKNOWN';
  end if;
  if assign_row_scope.kind in (null) then
    if assign_row_scope.value_id is not null or assign_row_scope.is_default then
      raise exception 'An owner scope has no value and no default' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
    end if;
  elsif assign_row_scope.value_id is null then
    raise exception 'A link scope needs the value the user is limited to' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  v_types := array[]::text[];
  if assign_row_scope.applies_to is not null and (
    cardinality(assign_row_scope.applies_to) = 0
    or not assign_row_scope.applies_to <@ v_types
  ) then
    raise exception 'applies_to must list record types of blocks.row-scopes.on' using errcode = '22023', hint = 'ROW_SCOPE_INVALID';
  end if;
  if not exists (select 1 from auth.users u where u.id = assign_row_scope.target_user) then
    raise exception 'No user has this id' using errcode = 'P0002', hint = 'ROW_SCOPE_USER_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."row_scopes" x
  where x."org_id" = assign_row_scope.tenant
    and x."user_id" = assign_row_scope.target_user
    and x."kind" = assign_row_scope.kind
    and coalesce(x."value_id", '00000000-0000-0000-0000-000000000000'::uuid) = coalesce(assign_row_scope.value_id, '00000000-0000-0000-0000-000000000000'::uuid)
  for update;
  if assign_row_scope.is_default then
    update "better_supabase"."row_scopes" x set "is_default" = false
    where x."org_id" = assign_row_scope.tenant
      and x."user_id" = assign_row_scope.target_user
      and x."kind" = assign_row_scope.kind
      and x."is_default"
      and x."id" is distinct from v_old."id";
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."row_scopes" ("org_id", "user_id", "kind", "value_id", "applies_to", "is_default", "created_by")
    values (assign_row_scope.tenant, assign_row_scope.target_user, assign_row_scope.kind, assign_row_scope.value_id, assign_row_scope.applies_to, assign_row_scope.is_default, auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."row_scopes" x set
      "applies_to" = assign_row_scope.applies_to,
      "is_default" = assign_row_scope.is_default
    where x."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id", 'kind', v_row."kind", 'valueId', v_row."value_id", 'appliesTo', to_jsonb(v_row."applies_to"), 'isDefault', v_row."is_default", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) from public, anon;
grant execute on function "better_supabase"."assign_row_scope"(uuid, uuid, text, uuid, text[], boolean) to authenticated, service_role;

-- Takes an assignment away. Needs row_scopes.manage in its tenant.
create or replace function "better_supabase"."revoke_row_scope"(scope uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."row_scopes";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."row_scopes" x where x."id" = revoke_row_scope.scope;
  if v_row."id" is null then
    return false;
  end if;
  if not (false or (v_row."user_id" = (select auth.uid()) or coalesce(better_supabase.can('tenant', v_row."org_id", 'row_scopes.manage'), false))) then
    return false;
  end if;
  if not (false or coalesce(better_supabase.can('tenant', v_row."org_id", 'row_scopes.manage'), false)) then
    raise exception 'You need row_scopes.manage to revoke a row scope' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  delete from "better_supabase"."row_scopes" x where x."id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."revoke_row_scope"(uuid) from public, anon;
grant execute on function "better_supabase"."revoke_row_scope"(uuid) to authenticated, service_role;

-- The assignments of a user in a tenant: the caller's own (target_user null),
-- or anyone's with row_scopes.manage.
create or replace function "better_supabase"."list_row_scopes"(tenant uuid, target_user uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := coalesce(list_row_scopes.target_user, auth.uid());
begin
  if v_user is distinct from auth.uid()
    and not coalesce(better_supabase.can('tenant', list_row_scopes.tenant, 'row_scopes.manage'), false) then
    raise exception 'You need row_scopes.manage to read another user''s row scopes' using errcode = '42501', hint = 'ROW_SCOPE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'kind', x."kind", 'valueId', x."value_id", 'appliesTo', to_jsonb(x."applies_to"), 'isDefault', x."is_default", 'createdBy', x."created_by", 'createdAt', x."created_at") order by x."kind", x."created_at", x."id")
    from "better_supabase"."row_scopes" x
    where x."org_id" = list_row_scopes.tenant and x."user_id" = v_user
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_row_scopes"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_row_scopes"(uuid, uuid) to authenticated, service_role;

-- The declared scopes: record type, kind, relation and column.
create or replace function "better_supabase"."row_scope_kinds"()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select '[]'::jsonb
$$;
revoke execute on function "better_supabase"."row_scope_kinds"() from public, anon;
grant execute on function "better_supabase"."row_scope_kinds"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."row_scopes" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('row_scopes.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."row_scopes" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."row_scopes" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."row_scopes" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- What row-scopes declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_row_scopes"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"row-scopes","level":4,"operations":{"manage":"row_scopes.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_row_scopes"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_row_scopes"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_201_row_scopes.sql
-- better-supabase module: row-scopes
-- @bsb-block-data row-scopes
-- @bsb-hash sha256:2b01cb05ccbf8736343b98035b139e9fbb9720af9e827804bf4379c840b2fbcf
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('row-scopes', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
